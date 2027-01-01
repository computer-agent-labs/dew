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
    addDesktopFollowSwitchingOffTests(s)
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
      let switches = DesktopFollow.orderingFrontSwitches
      guard switches else { try ctx.envBlocked("\"switch to a Space with open windows for the application\" is off here") }
      guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else { try ctx.envBlocked("no Accessibility or event posting here") }
      let home = try ctx.unwrap(DesktopSpaces.desktops(of: w).first, "the main window's desktop")
      if DesktopSpaces.other(than: home) == nil { MissionControlDesktops.addDesktop() }
      let away = try ctx.unwrap(DesktopSpaces.other(than: home), "a second desktop (added in Mission Control)")
      // The main window's display, taken while its desktop shows: the person's desktop is on it (the primary display, on a
      // Mac with several, may show another desktop).
      let display = try ctx.unwrap(w.screen, "the main window's display")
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
        if DesktopSpaces.shown(with: home) != home { await MissionControlDesktops.step(toward: home, from: DesktopSpaces.shown(with: home), ctx) }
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
        try await ctx.waitUntil("\(label): the display on the other desktop", timeout: 5) { DesktopSpaces.shown(with: home) == away }
        try ctx.require(!w.isOnActiveSpace, "\(label): the main window off the desktop showing")
        return modsClear(label, "⌃→")
      }

      /// Another app's window in front on the desktop showing.
      @MainActor func cover(_ label: String) async throws -> CoverWindow {
        let area = display.visibleFrame
        let window = try await CoverWindow(ctx, NSRect(x: area.minX + 80, y: area.minY + 80, width: 700, height: 500))
        ctx.onCleanup { window.close() }
        try await ctx.waitUntil("\(label): the other app in front", timeout: 8) {
          !NSApp.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid
        }
        try await DesktopSpaces.requireInFront(window, near: w, label, ctx)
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
        _ = await ctx.poll(timeout: wait, interval: 0.05) { DesktopSpaces.shown(with: home) == home && target.isOnActiveSpace }
        await ctx.sleep(0.4)
        let now = DesktopSpaces.shown(with: home), on = DesktopSpaces.desktops(of: target)
        let verdict = now == home ? "switched" : on.contains(now) ? "window came to the person's desktop" : "didn't switch"
        ctx.captureScreen(display, "desktop-\(label)")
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
        let area = display.visibleFrame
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
        ctx.log("DESKTOP \(label): main window on \(on), its engine windows on \(at), showing \(DesktopSpaces.shown(with: home))")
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

/// With Desktop & Dock's "When switching to an application, switch to a Space with open windows for the application"
/// off (the Mac hosts have it off), the ways back to the app leave the person on their desktop, as in other Mac apps: a
/// click on the Dock icon (Launch Services' reopen, as the Dock sends), and "Keep in" or "Open in" › another workspace on
/// a link's mini-window (for a page that was already open too). Dew comes in front; its window stays on its own desktop. Anything else that asks for the window takes them to it: the Window
/// menu, ⌥O, Needs You's Go to it, the Agents menu bar item's Show, Settings from a mini-window, a page in a workspace
/// another window shows. macOS goes to the window's desktop as Dew orders it front; where it won't (the Dock's own key
/// off, as on the Mac hosts), the window comes to them instead. Each case leaves a screen capture (`desktop-off-…`).
extension UISuites {
  func addDesktopFollowSwitchingOffTests(_ s: E2ESuite) {
    s.test("desktop: with Space switching off, the Dock icon, Keep in and Open in leave the person on their desktop; the Window menu, ⌥O, Needs You's Go to it, the Agents menu bar item's Show, Settings from a mini-window and a page in another window's workspace take them to the window",
           timeout: 240, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let windows = try ctx.unwrap(app.services.windows, "windows")
      let dew = Bundle.main.bundleURL.path
      guard !DesktopFollow.macOSSwitches else { try ctx.envBlocked("\"switch to a Space with open windows for the application\" is on here") }
      guard CGPreflightPostEventAccess() else { try ctx.envBlocked("no event posting here (⌃→)") }
      // On the desktop showing where ⌃→ and Mission Control act (the active one): a window restored to another display
      // (a background display some test Macs have, with a single desktop, even at the same place as this one) has no
      // other desktop to leave it on.
      let shown = DesktopSpaces.active()
      if shown != 0, Set(DesktopSpaces.desktops(of: w)).isDisjoint(with: DesktopSpaces.ordered(containing: shown)) {
        DesktopSpaces.move(w, to: shown)
        _ = await ctx.poll(timeout: 3) { DesktopSpaces.desktops(of: w) == [shown] }
      }
      let home = try ctx.unwrap(DesktopSpaces.desktops(of: w).first, "the main window's desktop")
      // Taken while its desktop shows: the person's desktop is on it (the primary display, on a Mac with several, may show
      // another desktop).
      let display = try ctx.unwrap(w.screen, "the main window's display")
      if DesktopSpaces.other(than: home) == nil, AXIsProcessTrusted() { MissionControlDesktops.addDesktop() }
      guard let away = DesktopSpaces.other(than: home) else {
        try ctx.envBlocked("no other desktop on the main window's display (\(w.screen?.localizedName ?? "none"), "
                             + "\(NSStringFromRect(w.screen?.frame ?? .zero)), desktop \(home)), "
                             + "\(AXIsProcessTrusted() ? "and adding one in Mission Control didn't" : "and no Accessibility to add one"); "
                             + "active \(shown), displays \(DesktopSpaces.layout()), screens "
                             + NSScreen.screens.map { "\($0.localizedName) \(NSStringFromRect($0.frame))" }.joined(separator: ", "))
      }
      let switchesOnOrderingFront = DesktopFollow.orderingFrontSwitches
      ctx.log("DESKTOP OFF setup: home \(home), away \(away), active \(shown) on \(w.screen?.localizedName ?? "?"), displays \(DesktopSpaces.layout()), "
                + "macOS \(ProcessInfo.processInfo.operatingSystemVersionString), macOS switches as Dew orders a window front: \(switchesOnOrderingFront)")

      @MainActor func backHome() async {
        if w.isMiniaturized { w.deminiaturize(nil) }
        if DesktopSpaces.desktops(of: w) != [home] { DesktopSpaces.move(w, to: home) }
        if DesktopSpaces.shown(with: home) != home { await MissionControlDesktops.step(toward: home, from: DesktopSpaces.shown(with: home), ctx) }
        windows.activate(app)
        NSApp.activate(ignoringOtherApps: true)
        DesktopFollow.leavingAlone { w.makeKeyAndOrderFront(nil) }
        _ = await ctx.poll(timeout: 3) { NSApp.isActive && w.isKeyWindow && w.isOnActiveSpace }
        await ctx.sleep(0.5)
      }
      ctx.onCleanup { await backHome() }
      /// The person on the other desktop, the main window left home.
      @MainActor func goAway(_ label: String) async throws {
        await backHome()
        await MissionControlDesktops.step(toward: away, from: home, ctx)
        try await ctx.waitUntil("\(label): the display on the other desktop", timeout: 5) { DesktopSpaces.shown(with: home) == away }
        try ctx.require(!w.isOnActiveSpace, "\(label): the main window off the desktop showing")
      }
      /// Another app's window in front on the desktop showing.
      @MainActor func cover(_ label: String) async throws -> CoverWindow {
        let area = display.visibleFrame
        let window = try await CoverWindow(ctx, NSRect(x: area.minX + 80, y: area.minY + 80, width: 700, height: 500))
        ctx.onCleanup { window.close() }
        try await ctx.waitUntil("\(label): the other app in front", timeout: 8) {
          !NSApp.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid
        }
        try await DesktopSpaces.requireInFront(window, near: w, label, ctx)
        return window
      }
      /// A link from the other app: its mini-window on the desktop showing, key, Dew active.
      @MainActor func linkMini(_ label: String) async throws -> (NSWindow, BrowserTab) {
        let url = try ctx.fixture("/popup/links.html", ["via": "desktop-off-\(label)-\(UUID().uuidString.prefix(8))"])
        try UISuites.launchServicesOpen(["-a", dew, url.absoluteString])
        try await ctx.waitUntil("\(label): its mini-window opens", timeout: 8) { app.effects.miniWindowTabs.contains { $0.url == url } }
        let tab = try ctx.unwrap(app.effects.miniWindowTabs.first { $0.url == url }, "\(label): its page")
        ctx.onCleanup { app.actions.removeTab(tab, canUndo: false) }
        let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tab.id.uuidString), "\(label): its mini-window")
        ctx.env.registerOwnWindow(mini)
        try await ctx.waitUntil("\(label): Dew active with the mini-window key", timeout: 5) { NSApp.isActive && mini.isKeyWindow }
        try ctx.require(mini.isOnActiveSpace && !w.isOnActiveSpace, "\(label): the mini-window here, the main window on its own desktop")
        await ctx.sleep(0.6)
        return (mini, tab)
      }
      /// Where the person and `window` (the main window) are once the path ran, with a Space-change count and a capture.
      @MainActor func after(_ label: String, of window: NSWindow? = nil, _ act: () async throws -> Void) async throws -> (stayed: Bool, windowHome: Bool) {
        let target = window ?? w
        var changes = 0
        let center = NSWorkspace.shared.notificationCenter
        let token = center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { _ in
          MainActor.assumeIsolated { changes += 1 }
        }
        defer { center.removeObserver(token) }
        try await act()
        // Past `DesktopFollow.switchWait` and a move's half second.
        await ctx.sleep(2.5)
        let now = DesktopSpaces.shown(with: home), on = DesktopSpaces.desktops(of: target)
        ctx.captureScreen(display, "desktop-off-\(label)")
        ctx.log("DESKTOP OFF \(label): showing \(now == away ? "the person's" : now == home ? "the window's" : "\(now)") desktop, window on "
                  + "\(on == [home] ? "its own" : on == [away] ? "the person's" : "\(on)"), Space changes \(changes), Dew active \(NSApp.isActive), "
                  + "window key \(target.isKeyWindow), front \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"), "
                  + "the keyboard's display showing \(DesktopSpaces.active()), displays \(DesktopSpaces.layout()), "
                  + "the main window's display \(target.screen == display ? "unchanged" : target.screen?.localizedName ?? "none")")
        return (now == away, on == [home])
      }
      /// A path that takes the person to `window`: to its desktop, or, where macOS doesn't switch as Dew orders it front,
      /// the window to theirs (`DesktopFollow.go`); either way in front with the keyboard.
      @MainActor func expectTaken(_ label: String, _ r: (stayed: Bool, windowHome: Bool), _ window: NSWindow, _ shown: String = "") {
        if switchesOnOrderingFront {
          ctx.expect(!r.stayed && r.windowHome && window.isOnActiveSpace && window.isKeyWindow,
                     "\(label): the person goes to the window's desktop\(shown), the window in front with the keyboard")
        } else {
          ctx.expect(r.stayed && !r.windowHome && window.isOnActiveSpace && window.isKeyWindow,
                     "\(label): macOS doesn't switch here: the window comes to the person's desktop\(shown), with the keyboard")
        }
      }

      /// Esc on what `label` opened in the main window: the mini-window it came from in front with the keyboard, and the
      /// person back on its desktop (where the window came to theirs instead, they never left it).
      @MainActor func expectEscGoesBack(_ label: String, to mini: NSWindow, _ taken: (stayed: Bool, windowHome: Bool)) async throws {
        let back = try await after("\(label)-esc") {
          await E2EInput.press(.escape, in: w)
          _ = await ctx.poll(timeout: 4) { mini.isKeyWindow && mini.isOnActiveSpace }
        }
        ctx.expect(mini.isKeyWindow && mini.isOnActiveSpace, "\(label): Esc gives the mini-window the keyboard back, on the desktop showing",
                   "key \(mini.isKeyWindow), on the desktop showing \(mini.isOnActiveSpace)")
        ctx.expect(back.stayed && back.windowHome == taken.windowHome, "\(label): Esc takes the person back to the mini-window's desktop, the window left where it was")
      }

      // A click on the Dock icon, another app in front on the person's desktop.
      try await goAway("dock-click")
      do {
        let c = try await cover("dock-click")
        defer { c.close() }
        let r = try await after("dock-click") { try UISuites.launchServicesOpen(["-a", dew]) }
        ctx.expect(r.stayed && r.windowHome, "dock-click: the person stays on their desktop, the window on its own")
        ctx.expect(NSApp.isActive, "dock-click: Dew comes in front")
      }

      // The Window menu's item for the main window, Dew in front on the person's desktop (a mini-window there): picked, it
      // takes them to the window.
      try await goAway("window-menu")
      do {
        let c = try await cover("window-menu")
        defer { c.close() }
        let (_, tab) = try await linkMini("window-menu")
        let menu = try ctx.unwrap(NSApp.windowsMenu, "window-menu: the Window menu")
        menu.update()
        let index = try ctx.unwrap(menu.items.firstIndex { ($0.target as AnyObject?) === w }, "window-menu: the main window's item")
        let r = try await after("window-menu") { menu.performActionForItem(at: index) }
        expectTaken("window-menu", r, w)
        app.effects.closeMiniWindow(tab)
      }

      // "Keep in <workspace>" on a link's mini-window.
      try await goAway("keep-in")
      do {
        let c = try await cover("keep-in")
        defer { c.close() }
        let (mini, tab) = try await linkMini("keep-in")
        let keep = try await ctx.visibleControl("miniWindow.openIn.\(tab.id.uuidString)", in: mini, "Keep in")
        let r = try await after("keep-in") {
          await E2EInput.click(at: NSPoint(x: keep.midX, y: keep.midY), in: mini)
          try await ctx.waitUntil("keep-in: the page back in the main window", timeout: 4) { !app.effects.miniWindows.isOpen(tab) }
        }
        ctx.expect(r.stayed && r.windowHome, "keep-in: the person stays on their desktop, the window on its own")
      }

      // ⌥O on a link's mini-window: the page they asked for, in its window.
      try await goAway("opt-o")
      do {
        let c = try await cover("opt-o")
        defer { c.close() }
        let (mini, tab) = try await linkMini("opt-o")
        let r = try await after("opt-o") {
          await E2EInput.press("o", modifiers: .option, in: mini)
          try await ctx.waitUntil("opt-o: the page back in the main window", timeout: 4) { !app.effects.miniWindows.isOpen(tab) }
        }
        expectTaken("opt-o", r, w)
      }

      // Needs You's Go to it, for a question a page hidden in the main window asks: the page they asked for.
      await backHome()
      let t = try await ctx.workspace(d, "Desktop off asks", tree: [("asker", []), ("other", [])],
                                      urls: [try ctx.fixture("/tab", ["n": "asker"]), try ctx.fixture("/tab", ["n": "other"])])
      try await ctx.clickRow(d, w, t["asker"])
      _ = try await ctx.readyBrowser(d, w, t["asker"])
      try await ctx.clickRow(d, w, t["other"])
      try await ctx.waitUntil("go-to-it: the other page shows", timeout: 5) { ctx.isDisplayed(d, w, t["other"]) }
      let askerID = try ctx.unwrap(UUID(uuidString: t["asker"]), "go-to-it: the asking page")
      let askerTab = try ctx.unwrap(app.library.tab(withID: askerID), "go-to-it: its page")
      ctx.onCleanup { PageCards.existingPresenter(for: askerID)?.take().forEach(ModalPresenter.answerDefault) }
      try await goAway("go-to-it")
      do {
        let c = try await cover("go-to-it")
        defer { c.close() }
        let (_, tab) = try await linkMini("go-to-it")
        let needsYou = app.services.needsYou
        // In the key mini-window, where the person clicks its Go to it.
        @MainActor func card() -> NeedsYou.Entry? {
          needsYou.host.map { needsYou.cards(for: $0) }?.first { $0.kind == .waitingPage && $0.tabID == askerID }
        }
        app.effects.present(permission: MockPermissionRequest.make(origin: URL(string: "https://maps.example.com"), kinds: [.geolocation]),
                            for: askerTab)
        try await ctx.waitUntil("go-to-it: a needs-you card for it", timeout: 5) { card() != nil }
        let entry = try ctx.unwrap(card(), "go-to-it: its card")
        let r = try await after("go-to-it") {
          needsYou.goTo(entry)
          try await ctx.waitUntil("go-to-it: its page shows", timeout: 4) { ctx.isDisplayed(d, w, t["asker"]) }
        }
        expectTaken("go-to-it", r, w, ", its page shown")
        app.effects.closeMiniWindow(tab)
      }

      // The Agents menu bar item's Show, for an agent's question on that hidden page, clicked over another app: the page. Test launches don't install the item (`isDevOrTestLaunch`), so the test does.
      await backHome()
      try await ctx.clickRow(d, w, t["other"])
      try await ctx.waitUntil("menubar-show: the other page shows", timeout: 5) { ctx.isDisplayed(d, w, t["other"]) }
      let presence = AgentPresence.shared
      let agent = AgentCallerKey.agent("e2e-desktop-off"), run = UUID(), questionID = UUID()
      AgentStatusItem.shared.install()
      presence.began(agent, label: "E2E Agent", color: .sky, id: run) {}
      let asking = Task { @MainActor in
        await presence.ask(tabID: askerID, message: "Sign in, then press Done", key: agent, label: "E2E Agent", color: nil,
                           allowsReply: false, questionID: questionID, timeout: 120)
      }
      ctx.onCleanup {
        presence.resolve(questionID, .withdrawn)
        asking.cancel()
        presence.finished(agent, id: run, pages: [])
        presence.forget(agent)
        AgentStatusItem.shared.update()
      }
      try await ctx.waitUntil("menubar-show: the agent's question is up", timeout: 5) { presence.question(on: askerID)?.id == questionID }
      AgentStatusItem.shared.update()
      @MainActor func find<T: NSView>(_ type: T.Type, in view: NSView?, _ match: (T) -> Bool = { _ in true }) -> T? {
        guard let view else { return nil }
        if let hit = view as? T, match(hit) { return hit }
        for sub in view.subviews { if let hit = find(type, in: sub, match) { return hit } }
        return nil
      }
      @MainActor func item() -> NSStatusBarButton? {
        NSApp.windows.lazy.filter { $0.isVisible && String(describing: type(of: $0)).contains("StatusBarWindow") }
          .compactMap { find(NSStatusBarButton.self, in: $0.contentView) { $0.image?.accessibilityDescription == "Agents in Dew" } }.first
      }
      try await ctx.waitUntil("menubar-show: the Agents item in the menu bar", timeout: 5) { item() != nil }
      try await goAway("menubar-show")
      do {
        let c = try await cover("menubar-show")
        defer { c.close() }
        let button = try ctx.unwrap(item(), "menubar-show: the Agents item")
        let before = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        // The person's click on the item: its panel opens over the other app, with the keyboard.
        button.performClick(nil)
        @MainActor func show() -> NSButton? {
          NSApp.windows.lazy.filter { $0.isVisible && !before.contains(ObjectIdentifier($0)) }
            .compactMap { find(NSButton.self, in: $0.contentView) { $0.accessibilityIdentifier() == "agents.show" } }.first
        }
        try await ctx.waitUntil("menubar-show: its panel with Show", timeout: 5) { show() != nil && NSApp.isActive }
        try ctx.require(!w.isOnActiveSpace, "menubar-show: the main window still on its own desktop")
        let showButton = try ctx.unwrap(show(), "menubar-show: Show")
        let r = try await after("menubar-show") {
          showButton.performClick(nil)
          try await ctx.waitUntil("menubar-show: its page shows", timeout: 4) { ctx.isDisplayed(d, w, t["asker"]) }
        }
        expectTaken("menubar-show", r, w, ", its page shown")
      }

      // Settings (⌘,) from a link's mini-window: it shows in the browser window, where the person is taken.
      try await goAway("settings-from-mini")
      do {
        let c = try await cover("settings-from-mini")
        defer { c.close() }
        let (mini, tab) = try await linkMini("settings-from-mini")
        let env = try ctx.unwrap(app.commandSystem?.env, "settings-from-mini: the command environment")
        ctx.onCleanup { while env.modals.modal != nil { env.modals.dismiss() } }
        let r = try await after("settings-from-mini") {
          await E2EInput.press(",", modifiers: .command, in: mini)
          try await ctx.waitUntil("settings-from-mini: Settings opens in the main window", timeout: 5) {
            E2EViewFrames.frame("preferences.search", in: w) != nil
          }
        }
        expectTaken("settings-from-mini", r, w, ", Settings shown")
        try await expectEscGoesBack("settings-from-mini", to: mini, r)
        while env.modals.modal != nil { env.modals.dismiss() }
        app.effects.closeMiniWindow(tab)
      }

      // New page (⌘T) from there: the same way, both ways. What's typed right behind it, and on while the desktop slides,
      // is the New Page's. Over a page with no question up (the one above still has its own): under one, ⌘T opens nothing.
      await backHome()
      try await ctx.clickRow(d, w, t["other"])
      try await ctx.waitUntil("new-page-from-mini: a page with no question shows", timeout: 5) {
        ctx.isDisplayed(d, w, t["other"]) && !app.isShowingUIModal
      }
      try await goAway("new-page-from-mini")
      do {
        let c = try await cover("new-page-from-mini")
        defer { c.close() }
        let (mini, tab) = try await linkMini("new-page-from-mini")
        let env = try ctx.unwrap(app.commandSystem?.env, "new-page-from-mini: the command environment")
        let mode = env.shortcuts.mappingMode
        env.setMappingMode(.modern)
        defer { env.setMappingMode(mode) }
        let r = try await after("new-page-from-mini") {
          @MainActor func post(_ events: [NSEvent]) { for event in events { NSApp.postEvent(event, atStart: false) } }
          post(CommandTrackSuites.keyEvents("t", modifiers: .command, in: mini) + "dbx".flatMap { CommandTrackSuites.keyEvents($0, in: mini) })
          var sliding = 0
          for character in "typed on the way" {
            try? await Task.sleep(for: .milliseconds(60))
            if !w.isOnActiveSpace { sliding += 1 }
            post(CommandTrackSuites.keyEvents(character, in: NSApp.keyWindow ?? mini))
          }
          ctx.log("DESKTOP OFF new-page-from-mini: \(sliding) keys typed before the window's desktop showed")
          _ = await ctx.poll(timeout: 4) { env.currentLazySearchModel()?.searchText == "dbxtyped on the way" }
          ctx.expectEqual(env.currentLazySearchModel()?.searchText, "dbxtyped on the way", "new-page-from-mini: all that was typed, in order")
          ctx.expect(app.displayedPrimaryTab?.isNewPage == true, "new-page-from-mini: the New Page shows in the main window")
          ctx.expect(app.effects.miniWindows.isOpen(tab) && !tab.liveState.pendingDeletion, "new-page-from-mini: the link's page untouched")
        }
        expectTaken("new-page-from-mini", r, w, ", its New Page shown")
        try await expectEscGoesBack("new-page-from-mini", to: mini, r)
        while env.modals.modal != nil { env.modals.dismiss() }
        app.effects.closeMiniWindow(tab)
      }

      // "Open in" › another workspace (⌄, `openInWorkspace`) on a link's mini-window showing a page that was already open: a
      // way back to the app, as Keep in is. The page stays where it was, a copy goes there, and the person stays.
      await backHome()
      let openURL = try ctx.fixture("/popup/links.html", ["via": "desktop-off-open-in-\(UUID().uuidString.prefix(8))"])
      try UISuites.launchServicesOpen(["-a", dew, openURL.absoluteString])
      try await ctx.waitUntil("open-in: its mini-window opens", timeout: 8) { app.effects.miniWindowTabs.contains { $0.url == openURL } }
      let kept = try ctx.unwrap(app.effects.miniWindowTabs.first { $0.url == openURL }, "open-in: its page")
      ctx.onCleanup { app.actions.removeTab(kept, canUndo: false) }
      app.effects.returnFromMiniWindow(kept)
      try await ctx.waitUntil("open-in: the page kept", timeout: 4) { !app.effects.miniWindows.isOpen(kept) }
      let target = app.actions.createWorkspace(title: "Open in \(UUID().uuidString.prefix(6))", icon: "", goTo: false)
      ctx.onCleanup { app.deleteWorkspace(target.id, undoable: false) }
      try ctx.require(kept.workspace !== target, "open-in: the page in another workspace than the one picked")
      try await goAway("open-in")
      do {
        let c = try await cover("open-in")
        defer { c.close() }
        // The same link again: the open page, in a mini-window on the person's desktop.
        try UISuites.launchServicesOpen(["-a", dew, openURL.absoluteString])
        try await ctx.waitUntil("open-in: the open page in a mini-window", timeout: 8) {
          app.effects.miniWindows.isOpen(kept) && app.effects.miniWindows.showsAlreadyOpenPage(kept)
        }
        let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: kept.id.uuidString), "open-in: its mini-window")
        ctx.env.registerOwnWindow(mini)
        try await ctx.waitUntil("open-in: Dew active with the mini-window key", timeout: 5) { NSApp.isActive && mini.isKeyWindow }
        let r = try await after("open-in") {
          app.effects.openInWorkspace(kept, target, remember: false)
          try await ctx.waitUntil("open-in: a copy in the workspace picked", timeout: 4) {
            !app.effects.miniWindows.isOpen(kept) && target.tabs.contains { $0.url == openURL }
          }
        }
        ctx.expect(r.stayed && r.windowHome, "open-in: the person stays on their desktop, the window on its own")
        ctx.expect(kept.workspace !== target, "open-in: the open page stays where it was")
      }

      // A page in a workspace a second window shows, picked from a link's mini-window: that window, where the page shows,
      // is where the person is taken (`BrowserWindows.libraryWindowStateDidChange`).
      await backHome()
      let second = try ctx.unwrap(windows.openNewWindow(presentsSearch: false), "other-window: a second window")
      let w2 = try ctx.unwrap(second.window, "other-window: the second window")
      ctx.env.registerOwnWindow(w2)
      ctx.onCleanup { if !second.isClosed { w2.close() } }
      // Made in the second window, the active one now; then the main window active again, on its own workspace.
      let other = try await ctx.workspace(d, "Desktop off other window", tree: [("shown", [])])
      try ctx.require(second.currentWorkspace?.id.uuidString == other.ws, "other-window: the second window shows its workspace")
      if DesktopSpaces.desktops(of: w2) != [home] { DesktopSpaces.move(w2, to: home) }
      try await goAway("other-window")
      do {
        let c = try await cover("other-window")
        defer { c.close() }
        let (_, tab) = try await linkMini("other-window")
        try ctx.require(!w2.isOnActiveSpace && second.currentWorkspace?.id.uuidString == other.ws && windows.active === app,
                        "other-window: the second window on the window's desktop showing its workspace, the main window the active one")
        let r = try await after("other-window", of: w2) {
          await d.e2eSelectWorkspace(id: other.ws)
          try await ctx.waitUntil("other-window: the second window key", timeout: 4) { w2.isKeyWindow }
        }
        expectTaken("other-window", r, w2, ", the page's window")
        ctx.expect(DesktopSpaces.desktops(of: w) == [home], "other-window: the main window stays on its own desktop")
        app.effects.closeMiniWindow(tab)
      }
      w2.performClose(nil)
      try await ctx.waitUntil("other-window: the second window closed", timeout: 6) { second.isClosed }
    }
  }
}
