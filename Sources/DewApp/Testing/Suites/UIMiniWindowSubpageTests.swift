#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import ApplicationServices
import DewCore
import DewEngine

/// A link that wants a new tab from a page popped out in the key mini-window
/// asks "Open subpage?" inside the mini-window. Esc and a click on the dimmed page cancel
/// (no tab, the engine's child is closed); Return returns the mini-window and opens the subpage as the page's
/// switched-to child in the main window, keeping Chromium's child browser (its `window.opener` is the page).
extension UISuites {
  func addMiniWindowSubpageTests(_ s: E2ESuite) {
    s.test("mini-window: a link asks \"Open subpage?\" there; Esc / a click outside cancel; Return opens it in the main window",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Subpage", tree: [("page", [])])
      let (ws, page) = (t.ws, t["page"])
      let pageID = try ctx.unwrap(UUID(uuidString: page), "page id")
      try await ctx.clickRow(d, w, page)
      let b = try await ctx.readyBrowser(d, w, page, fixtureReady: false)
      if !ctx.runner.engineIsMock { try await ctx.loadFixture(b, "/popup/links.html") }

      await d.e2eOpenMiniWindow(tabID: page)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: page) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: page), "mini-window")
      ctx.env.registerOwnWindow(mini)
      ctx.onCleanup { if d.e2eMiniWindow(tabID: page) != nil { app.effects.miniWindows.close(tabID: pageID) } }
      try await ctx.waitUntil("page shown in the mini-window", timeout: 3) { b.view.window === mini }
      mini.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("mini-window is key", timeout: 3) { mini.isKeyWindow }
      if !ctx.runner.engineIsMock { try await ctx.waitForJS(b, "document.visibilityState === 'visible'", timeout: 5) }

      @MainActor func prompt() -> ConfirmationRequest? { app.effects.miniWindows.prompt(for: pageID)?.request }
      @MainActor func openLink(_ selector: String, disposition: OpenDisposition, modifiers: NSEvent.ModifierFlags) async throws {
        if let mock = b as? MockBrowserHandle {
          mock.simulateWindowOpen(url: URL(string: "https://example.com/child?via=\(selector.dropFirst())"), disposition: disposition)
        } else {
          await E2EInput.click(at: try await ctx.windowPoint(for: selector, handle: b), in: mini, modifiers: modifiers)
        }
        try await ctx.waitUntil("\"Open subpage?\" shown in the mini-window (\(selector))", timeout: 4) { prompt()?.title == "Open subpage?" }
        ctx.expectEqual(prompt()?.message, "Minimize this mini-window to open link", "prompt text")
        ctx.expectEqual(prompt()?.buttons.map(\.title) ?? [], ["Close popout & open subpage", "Cancel"], "prompt buttons")
        ctx.expect(ctx.children(d, ws, of: page).isEmpty, "no tab before the answer")
        ctx.expectEqual(app.runtime.pendingSubpageCount, 1, "the engine's child browser waits for the answer")
        ctx.expect(app.effects.miniWindows.window(for: pageID) === mini, "still popped out")
      }

      // A point on the page right of the dialog (blank in the fixture): dimmed by the scrim while the question shows.
      let card = b.view.convert(b.view.bounds, to: nil)
      let outside = NSPoint(x: card.maxX - 20, y: card.midY)
      @MainActor func pixelOutside() -> E2ECapture.Pixel? {
        guard let image = E2ECapture.windowImage(mini) else { return nil }
        return E2ECapture.pixel(image, atTopLeftPoint: CGPoint(x: outside.x, y: mini.frame.height - outside.y), scale: CGFloat(image.width) / mini.frame.width)
      }
      let undimmed = pixelOutside()

      // 1. ⌘-click, Esc: nothing opens, the child browser is closed.
      try await openLink("#plain", disposition: .newBackgroundTab, modifiers: .command)
      await ctx.sleep(0.4)   // the 0.2 s fade-in
      ctx.capture(mini, "open-subpage-prompt")
      if let undimmed, let dimmed = pixelOutside() {
        ctx.expect(dimmed.r < undimmed.r - 10 && dimmed.g < undimmed.g - 10 && dimmed.b < undimmed.b - 10,
                   "on screen: the page is dimmed under the question (the overlay is above the page view)", "\(undimmed) → \(dimmed)")
      } else {
        ctx.log("mini-window capture unavailable: dimming not checked")
      }
      await E2EInput.press(.escape, in: mini)
      try await ctx.waitUntil("Esc cancels", timeout: 3) { prompt() == nil }
      ctx.expect(ctx.children(d, ws, of: page).isEmpty, "Esc: no sub-page")
      try await ctx.waitUntil("Esc: the child browser is dropped", timeout: 3) { app.runtime.pendingSubpageCount == 0 }
      ctx.expect(d.e2eMiniWindow(tabID: page) != nil, "Esc: the page stays popped out")

      // 2. ⌘-click, click on the dimmed page outside the dialog.
      try await openLink("#plain", disposition: .newBackgroundTab, modifiers: .command)
      await E2EInput.click(at: outside, in: mini)
      try await ctx.waitUntil("a click on the dimmed page cancels", timeout: 3) { prompt() == nil }
      ctx.expect(ctx.children(d, ws, of: page).isEmpty, "click outside: no sub-page")
      ctx.expectEqual(app.runtime.pendingSubpageCount, 0, "click outside: the child browser is dropped")

      // 3. target=_blank (rel=opener), Return: the mini-window returns, the child opens in the main window.
      try await openLink("#blank-opener", disposition: .newForegroundTab, modifiers: [])
      await E2EInput.press(.returnKey, in: mini)
      try await ctx.waitUntil("the mini-window closes", timeout: 3) { d.e2eMiniWindow(tabID: page) == nil }
      try await ctx.waitUntil("the sub-page opens under the page", timeout: 4) { ctx.children(d, ws, of: page).count == 1 }
      let child = ctx.children(d, ws, of: page)[0]
      try await ctx.waitUntil("switched to the sub-page", timeout: 3) { d.e2eActiveTabID() == child }
      try await ctx.waitUntil("main window key again", timeout: 3) { w.isKeyWindow }
      ctx.expectEqual(app.runtime.pendingSubpageCount, 0, "no child left waiting")
      ctx.expect(ctx.tab(d, page) != nil, "the popped-out page is back in the sidebar")
      if !ctx.runner.engineIsMock {
        let childBrowser = try ctx.unwrap(d.e2eBrowser(tabID: child), "sub-page browser")
        ctx.expect(childBrowser.state.url?.query()?.contains("via=blank-opener") == true, "the sub-page is the link's page", childBrowser.state.url?.absoluteString)
        _ = try await ctx.waitForJS(childBrowser, "window.opener !== null", timeout: 5)
      }
      ctx.capture(w, "open-subpage-opened")
      ctx.checkTree(d, "after Open subpage")
    }

    // From another app: a link's mini-window, opened over Finder's window, and a link in it answered Yes. The window that
    // now shows the page comes forward with the keyboard and Dew active, the subpage shown in it: from behind Finder's
    // window, out of the Dock, the window showing the page's workspace while another window is the active one, and from
    // another desktop (to the desktop the person is on, as the mini-window was). The window server's order says who's in
    // front.
    s.test("mini-window: \"Open subpage?\" answered Yes in a link's mini-window from another app brings the window showing the subpage forward with the keyboard (behind another app, minimized, another window active, another desktop)",
           timeout: 180, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let windows = try ctx.unwrap(app.services.windows, "windows")
      let finder = try ctx.unwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first, "Finder")
      if OpenInWorkspaceUseCase.externalLinkPlan(for: try ctx.fixture("/popup/links.html", ["via": "probe"]), in: app.library).closePopOut {
        try ctx.skip("this profile opens links from other apps in the main window")
      }
      // Finder's window: a folder only this test has. Deleting it closes the window.
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Dew subpage \(UUID().uuidString.prefix(8))")
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      ctx.onCleanup { try? FileManager.default.removeItem(at: folder) }
      let dew = Bundle.main.bundleURL.path
      let own = ProcessInfo.processInfo.processIdentifier
      ctx.onCleanup {
        if w.isMiniaturized { w.deminiaturize(nil) }
        windows.activate(app)
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
      }

      /// The other app's process (Finder's, or a cover window's): "Finder" in the window order.
      var otherPID = finder.processIdentifier
      /// The windows on screen, front to back, by name.
      @MainActor func order(_ named: [(NSWindow, String)]) -> [String] {
        WindowOrderSampler.showing().prefix(8).map { window in
          if let name = named.first(where: { $0.0.windowNumber == window.number })?.1 { return name }
          return window.pid == otherPID ? "Finder" : window.pid == own ? "Dew#\(window.number)" : "pid \(window.pid)"
        }
      }
      @MainActor func backToDew(_ label: String) async throws {
        if w.isMiniaturized { w.deminiaturize(nil) }
        windows.activate(app)
        // Over any app in front (the app the person was using): `activate()` alone is refused then.
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("\(label): Dew in front, the main window key", timeout: 5) { NSApp.isActive && w.isKeyWindow && !w.isMiniaturized }
      }

      /// Finder comes in front (after `prepare`), a link through Launch Services opens its mini-window, `opened` runs, a
      /// target=_blank link clicked in the page asks "Open subpage?", Return answers Yes: `expected`'s window comes
      /// forward, in front of Finder's window, with the keyboard, its page the subpage.
      @MainActor func confirm(_ label: String, expected: @MainActor (BrowserTab) -> AppState?, byClick: Bool = false,
                              coverInFront: Bool = false,
                              prepare: () async throws -> Void = {}, opened: (BrowserTab) async throws -> Void = { _ in },
                              shots: String? = nil) async throws {
        try await backToDew(label)
        try await prepare()
        // The other app: Finder's window, or (`coverInFront`) a window of a process of its own on the desktop showing (Finder
        // has windows elsewhere: made active, macOS may go to them).
        var cover: CoverWindow?
        if coverInFront {
          // On the main window's display: on a Mac with several, the primary one may show another desktop.
          let area = try ctx.unwrap(w.screen, "\(label): the main window's display").visibleFrame
          let window = try await CoverWindow(ctx, NSRect(x: area.minX + 80, y: area.minY + 80, width: 700, height: 500))
          cover = window
          ctx.onCleanup { window.close() }
          otherPID = window.pid
          try await ctx.waitUntil("\(label): the other app in front", timeout: 8) {
            !NSApp.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid
          }
          try await DesktopSpaces.requireInFront(window, near: w, label, ctx)
        } else {
          otherPID = finder.processIdentifier
          try UISuites.launchServicesOpen(["-a", "Finder", folder.path])
          try await ctx.waitUntil("\(label): Finder in front", timeout: 8) { !NSApp.isActive && NSWorkspace.shared.frontmostApplication == finder }
        }
        defer { cover?.close() }
        await ctx.sleep(0.5)
        let url = try ctx.fixture("/popup/links.html", ["via": "subpage-forward-\(UUID().uuidString.prefix(8))"])
        try UISuites.launchServicesOpen(["-a", dew, url.absoluteString])
        try await ctx.waitUntil("\(label): its mini-window opens", timeout: 8) { app.effects.miniWindowTabs.contains { $0.url == url } }
        let tab = try ctx.unwrap(app.effects.miniWindowTabs.first { $0.url == url }, "\(label): its page")
        let tabID = tab.id.uuidString
        ctx.onCleanup {
          for child in tab.workspace?.tabs.filter({ $0.liveState.opener === tab }) ?? [] { app.actions.removeTab(child, canUndo: false) }
          app.actions.removeTab(tab, canUndo: false)
        }
        let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tabID), "\(label): its mini-window")
        ctx.env.registerOwnWindow(mini)
        try await ctx.waitUntil("\(label): Dew active with the mini-window key", timeout: 5) { NSApp.isActive && mini.isKeyWindow }
        let b = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "\(label): its page's browser")
        _ = try await ctx.waitForJS(b, "document.readyState === 'complete' && !!document.getElementById('blank-opener')", timeout: 10)
        try await opened(tab)
        try await ctx.waitUntil("\(label): the mini-window still key", timeout: 3) { mini.isKeyWindow }
        let ws = try ctx.unwrap(tab.workspace?.id.uuidString, "\(label): its workspace")
        await E2EInput.click(at: try await ctx.windowPoint(for: "#blank-opener", handle: b), in: mini, modifiers: [])
        try await ctx.waitUntil("\(label): \"Open subpage?\" asked in the mini-window", timeout: 4) {
          app.effects.miniWindows.prompt(for: tab.id)?.request?.title == "Open subpage?"
        }
        let target = try ctx.unwrap(expected(tab), "\(label): the window showing the page's workspace")
        let window = try ctx.unwrap(target.window, "\(label): its window")
        if byClick {
          // The person's click on "Close popout & open subpage", through the window server.
          guard CGPreflightPostEventAccess() else { try ctx.envBlocked("no event-posting access: a real click on the question's button is needed") }
          await ctx.sleep(0.4)  // the card's fade-in
          @MainActor func descendants(of view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants(of: $0) } }
          let views = ([mini] + (mini.childWindows ?? [])).compactMap(\.contentView).flatMap(descendants(of:))
          let button = try ctx.unwrap(views.first { $0 is PromptCard.ActionButton && $0.accessibilityLabel() == "Close popout & open subpage" },
                                      "\(label): the question's main button")
          let inWindow = button.convert(NSRect(x: button.bounds.midX, y: button.bounds.midY, width: 0, height: 0), to: nil).origin
          let onScreen = try ctx.unwrap(button.window, "\(label): the button's window").convertPoint(toScreen: inWindow)
          let primary = try ctx.unwrap(NSScreen.screens.first, "primary display")
          let point = CGPoint(x: onScreen.x, y: primary.frame.maxY - onScreen.y)
          if let shots, let screen = mini.screen ?? NSScreen.screens.first { ctx.captureScreen(screen, "\(shots)-asked") }
          let source = CGEventSource(stateID: .hidSystemState)
          E2ERealInput.post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left))
          await ctx.sleep(0.2)
          E2ERealInput.post(CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left))
          await ctx.sleep(0.08)
          E2ERealInput.post(CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left))
        } else {
          await E2EInput.press(.returnKey, in: mini)
        }
        try await ctx.waitUntil("\(label): the mini-window closes", timeout: 3) { d.e2eMiniWindow(tabID: tabID) == nil }
        try await ctx.waitUntil("\(label): the subpage opens under the page", timeout: 5) { ctx.children(d, ws, of: tabID).count == 1 }
        let child = ctx.children(d, ws, of: tabID)[0]
        let forward = await ctx.poll(timeout: 3, interval: 0.05) {
          NSApp.isActive && window.isKeyWindow && !window.isMiniaturized && window.isOnActiveSpace && target.mainPaneTab?.id.uuidString == child
        }
        await ctx.sleep(0.3)
        if let shots, let screen = window.screen ?? NSScreen.screens.first { ctx.captureScreen(screen, "\(shots)-after") }
        let names = order([(window, "target")] + (w === window ? [] : [(w, "main")]))
        let targetAt = names.firstIndex(of: "target"), finderAt = names.firstIndex(of: "Finder")
        ctx.expect(forward, "\(label): the window showing the subpage comes forward with the keyboard, Dew active",
                   "active \(NSApp.isActive), front app \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"), key \(window.isKeyWindow) "
                     + "(window #\(window.windowNumber); AppKit's key window: \(NSApp.keyWindow.map { "\(type(of: $0))#\($0.windowNumber)" } ?? "none")), minimized \(window.isMiniaturized), "
                     + "on this desktop \(window.isOnActiveSpace), its page the subpage \(target.mainPaneTab?.id.uuidString == child)")
        ctx.expect(targetAt != nil && (finderAt == nil || targetAt! < finderAt!), "\(label): it lies in front of Finder's window", names.joined(separator: " > "))
        ctx.expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == own, "\(label): Dew is the app in front for macOS",
                   NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none")
        ctx.log("\(label) after: \(names.joined(separator: " > "))")
      }

      let pointer = NSEvent.mouseLocation
      ctx.onCleanup {
        if let primary = NSScreen.screens.first { E2ERealInput.warp(CGPoint(x: pointer.x, y: primary.frame.maxY - pointer.y)) }
      }
      // `--e2e-subpage-cases=behind,click,minimized,hidden,windows,fullscreen,display,desktop-move,desktop-real,desktop-fallback` runs
      // only those (all by default).
      let only = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--e2e-subpage-cases=") }
        .map { Set($0.dropFirst("--e2e-subpage-cases=".count).split(separator: ",").map(String.init)) }
      func runs(_ key: String) -> Bool { only?.contains(key) ?? true }

      if runs("behind") {
        try await confirm("behind another app", expected: { tab in tab.workspace.flatMap(windows.window(showing:)) ?? windows.active })
      }
      if runs("click") {
        try await confirm("behind another app, the button clicked", expected: { tab in tab.workspace.flatMap(windows.window(showing:)) ?? windows.active },
                          byClick: true)
      }

      if runs("minimized") {
        try await confirm("minimized", expected: { _ in app }, prepare: {
          w.miniaturize(nil)
          try await ctx.waitUntil("minimized: the main window in the Dock", timeout: 5) { w.isMiniaturized }
        })
      }

      // Dew hidden (⌘H) before the link: its windows come back with the link's mini-window, the main window behind.
      ctx.onCleanup { if NSApp.isHidden { NSApp.unhideWithoutActivation() } }
      if runs("hidden") {
        try await confirm("hidden", expected: { _ in app }, byClick: true, prepare: {
          NSApp.hide(nil)
          try await ctx.waitUntil("hidden: Dew hidden", timeout: 3) { NSApp.isHidden }
        })
      }

      // Two windows: the page's workspace shown in the main window, the other one active (made so after the link).
      if runs("windows") {
        var second: AppState?
        try await confirm("another window active", expected: { _ in app }, opened: { tab in
          let elsewhere = app.actions.createWorkspace(title: "Elsewhere \(Int.random(in: 100...999))", icon: "🗂️", goTo: false)
          ctx.onCleanup { await d.e2eDeleteWorkspace(id: elsewhere.id.uuidString) }
          let other = windows.openWindow(showing: elsewhere, frame: NSRect(x: w.frame.minX + 60, y: w.frame.minY + 40, width: 900, height: 640), makeKey: false)
          second = other
          let w2 = try ctx.unwrap(other.window, "another window active: the second window")
          ctx.env.registerOwnWindow(w2)
          ctx.onCleanup { if !other.isClosed { w2.close() } }
          windows.activate(other)
          try await ctx.waitUntil("another window active: the second window is the active one", timeout: 3) {
            windows.active === other && windows.window(showing: tab.workspace!) === app
          }
        })
        if let second, let w2 = second.window {
          ctx.expect(!w2.isKeyWindow, "another window active: the second window doesn't take the keyboard")
          if !second.isClosed { w2.close() }
        }
      }

      // The main window in full screen, a desktop of its own: Finder and the link's mini-window on the desktop beside it.
      if runs("fullscreen") {
        let transitions = FullScreenTransitions(w)
        ctx.onCleanup {
          if w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
          transitions.stop()
        }
        try await confirm("main window in full screen", expected: { _ in app }, byClick: true, prepare: {
          w.toggleFullScreen(nil)
          try await ctx.waitUntil("full screen: the main window in full screen", timeout: 8) { w.styleMask.contains(.fullScreen) && transitions.inFlight == 0 }
          await ctx.sleep(1)
        })
        w.toggleFullScreen(nil)
        _ = await ctx.poll(timeout: 8) { !w.styleMask.contains(.fullScreen) && transitions.inFlight == 0 }
        await ctx.sleep(1)
      }

      // The main window on another display than Finder's window and the link's mini-window.
      if runs("display") {
        let frame = w.frame
        ctx.onCleanup { w.setFrame(frame, display: true) }
        if let finderScreen = w.screen, let other = NSScreen.screens.first(where: { $0 != finderScreen }) {
          try await confirm("main window on another display", expected: { _ in app }, prepare: {
            let area = other.visibleFrame
            w.setFrame(NSRect(x: area.minX + 40, y: area.minY + 40, width: min(frame.width, area.width - 80), height: min(frame.height, area.height - 80)),
                       display: true)
            try await ctx.waitUntil("another display: the main window on the other display", timeout: 3) { w.screen == other }
            ctx.log("another display: the main window on \(other.localizedName), Finder's and the link's on \(finderScreen.localizedName)")
          })
          w.setFrame(frame, display: true)
        } else {
          ctx.log("another display: one display here, case left out")
        }
      }

      // Another desktop where macOS won't switch (as with Desktop & Dock's setting off): the main window moved to another
      // ordinary desktop of its display, Finder and the mini-window on the one showing; Yes brings the window to the
      // person's desktop instead (`DesktopFollow`). Not on the Mac hosts (their other desktop is background runs' hidden
      // one). `desktop-real` below is the switch itself.
      let switches = DesktopFollow.orderingFrontSwitches
      /// The page's engine windows on the main window, shown, on its desktop: they go where it goes, and none is left on
      /// the desktop it left (where it would count as Dew's window there).
      @MainActor func enginesWithWindow(_ label: String) async {
        // Attached again once the window has moved (`DesktopFollow.move`: half a second on).
        _ = await ctx.poll(timeout: 3) {
          let engines = (w.childWindows ?? []).filter { DewEngineBootstrap.isGhostWindow($0) && $0.isVisible }
          return !engines.isEmpty && engines.allSatisfy { DesktopSpaces.desktops(of: $0) == DesktopSpaces.desktops(of: w) }
        }
        let engines = (w.childWindows ?? []).filter { DewEngineBootstrap.isGhostWindow($0) && $0.isVisible }
        let on = DesktopSpaces.desktops(of: w), at = engines.map { DesktopSpaces.desktops(of: $0) }
        let strays = NSApp.windows.filter { DewEngineBootstrap.isGhostWindow($0) && $0.isVisible && $0.parent == nil }
        ctx.log("\(label): main window on \(on), its engine windows on \(at), \(strays.count) shown with no window")
        ctx.expect(!engines.isEmpty && at.allSatisfy { $0 == on }, "\(label): the page's engine window is on the main window's desktop",
                   "window on \(on), engine windows on \(at)")
        ctx.expect(strays.isEmpty, "\(label): no page's engine window is left shown off its window",
                   strays.map { "on \(DesktopSpaces.desktops(of: $0))" }.joined(separator: "; "))
      }
      /// Desktop & Dock's "switch to a Space with open windows" (the Dock reads it as it starts, so it's restarted). It
      /// changes the Mac's own setting and restarts its Dock: called on a virtual Mac only (`onVirtualMac`), which on
      /// someone's own virtual Mac is theirs, turned back on after.
      @MainActor func dockSwitches(_ on: Bool) async {
        func run(_ tool: String, _ arguments: [String]) {
          let process = Process()
          process.executableURL = URL(fileURLWithPath: tool)
          process.arguments = arguments
          try? process.run()
          process.waitUntilExit()
        }
        run("/usr/bin/defaults", ["write", "com.apple.dock", "workspaces-auto-swoosh", "-bool", on ? "true" : "false"])
        run("/bin/launchctl", ["kickstart", "-k", "gui/\(getuid())/com.apple.Dock.agent"])
        CFPreferencesAppSynchronize("com.apple.dock" as CFString)
        _ = await ctx.poll(timeout: 5) { !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").isEmpty }
        await ctx.sleep(2)
        ctx.log("Desktop & Dock's switch \(on ? "on" : "off"): macOS switches \(DesktopFollow.orderingFrontSwitches)")
      }
      if runs("desktop-move") {
        let label = "another desktop, macOS not switching"
        if !switches {
          ctx.log("\(label): \"switch to a Space with open windows for the application\" is off here, case left out")
        } else if !onVirtualMac() {
          // Only macOS's own setting keeps macOS from switching (with nothing of Dew's on the person's desktop as the
          // mini-window closes, it switches): turned off and the Dock restarted, on a throwaway virtual Mac only.
          ctx.log("\(label): not a virtual Mac, where Desktop & Dock's switch can be turned off, case left out")
        } else {
          if let home = DesktopSpaces.desktops(of: w).first, DesktopSpaces.other(than: home) == nil, AXIsProcessTrusted() {
            MissionControlDesktops.addDesktop()
          }
          let home = try ctx.unwrap(DesktopSpaces.desktops(of: w).first, "\(label): the main window's desktop")
          let space = try ctx.unwrap(DesktopSpaces.other(than: home), "\(label): a second desktop on this display")
          await dockSwitches(false)
          var restored = false
          ctx.onCleanup {
            if !restored { await dockSwitches(true) }
            if DesktopSpaces.desktops(of: w) != [home] { DesktopSpaces.move(w, to: home) }
            if DesktopSpaces.shown(with: home) != home { await MissionControlDesktops.step(toward: home, from: DesktopSpaces.shown(with: home), ctx) }
          }
          try await confirm(label, expected: { _ in app }, prepare: {
            DesktopSpaces.move(w, to: space)
            let moved = await ctx.poll(timeout: 5) { DesktopSpaces.desktops(of: w) == [space] }
            try ctx.require(moved && !w.isOnActiveSpace, "\(label): the main window on the other desktop")
          })
          let now = DesktopSpaces.shown(with: home), on = DesktopSpaces.desktops(of: w)
          ctx.expect(now == home && on == [home], "\(label): the window comes to the person's desktop",
                     "desktop \(now), was \(home); the main window on \(on)")
          await enginesWithWindow(label)
          await dockSwitches(true)
          restored = true
          // Back home for the next case.
          if on != [home] { DesktopSpaces.move(w, to: home) }
        }
      }

      // The main window left on its desktop the way a person leaves it: the display goes to another desktop (⌃→, with a
      // desktop added in Mission Control when there's one only), another app's window opens there, the link's mini-window
      // with it, and the button is clicked. Yes takes the person back to the main window's desktop, the page's own window
      // attached to it again and shown. Needs "switch to a Space with open windows", Accessibility (Mission Control's
      // button) and event posting (⌃→): a test Mac's VM has them (the Mac hosts have the switch off).
      if runs("desktop-real") {
        let label = "another desktop, left there"
        if !switches {
          ctx.log("\(label): \"switch to a Space with open windows for the application\" is off here, case left out")
        } else if !AXIsProcessTrusted() || !CGPreflightPostEventAccess() {
          ctx.log("\(label): no Accessibility or event posting here, case left out")
        } else {
          let home = try ctx.unwrap(DesktopSpaces.desktops(of: w).first, "\(label): the main window's desktop")
          if DesktopSpaces.other(than: home) == nil { MissionControlDesktops.addDesktop() }
          let away = try ctx.unwrap(DesktopSpaces.other(than: home), "\(label): a second desktop (added in Mission Control)")
          ctx.onCleanup {
            if DesktopSpaces.desktops(of: w) != [home] { DesktopSpaces.move(w, to: home) }
            if DesktopSpaces.shown(with: home) != home { await MissionControlDesktops.step(toward: home, from: DesktopSpaces.shown(with: home), ctx) }
          }
          try await confirm(label, expected: { _ in app }, byClick: true, coverInFront: true, prepare: {
            await MissionControlDesktops.step(toward: away, from: home, ctx)
            try await ctx.waitUntil("\(label): the display on the other desktop", timeout: 5) { DesktopSpaces.shown(with: home) == away }
            try ctx.require(!w.isOnActiveSpace, "\(label): the main window off the desktop showing")
          }, shots: "subpage-other-desktop")
          let now = DesktopSpaces.shown(with: home), on = DesktopSpaces.desktops(of: w)
          ctx.expect(now == home && on == [home], "\(label): the person is taken back to the main window's desktop",
                     "desktop \(now), the window's \(home), the other \(away); the main window on \(on)")
          let kids = w.childWindows ?? []
          ctx.expect(!kids.isEmpty && kids.allSatisfy(\.isVisible), "\(label): the page's own window is attached to it again, shown",
                     "\(kids.count) child windows, \(kids.filter(\.isVisible).count) shown")
          await enginesWithWindow(label)
        }
      }

      // The fallback where macOS doesn't switch though it would: the person leaves the main window's desktop as above, and
      // Dew waits for a switch that doesn't come (Desktop & Dock's switch turned off as in `desktop-move`, Dew told it's
      // on: `DesktopFollow.switchesOnForTests`). After
      // `DesktopFollow.switchWait` the window comes to the person's desktop with Dew active, its page's own window on it,
      // shown on this desktop, and the page visible to itself.
      if runs("desktop-fallback") {
        let label = "another desktop, no switch"
        if !switches {
          ctx.log("\(label): \"switch to a Space with open windows for the application\" is off here, case left out")
        } else if !AXIsProcessTrusted() || !CGPreflightPostEventAccess() {
          ctx.log("\(label): no Accessibility or event posting here, case left out")
        } else if !onVirtualMac() {
          ctx.log("\(label): not a virtual Mac, where Desktop & Dock's switch can be turned off, case left out")
        } else {
          let home = try ctx.unwrap(DesktopSpaces.desktops(of: w).first, "\(label): the main window's desktop")
          if DesktopSpaces.other(than: home) == nil { MissionControlDesktops.addDesktop() }
          let away = try ctx.unwrap(DesktopSpaces.other(than: home), "\(label): a second desktop (added in Mission Control)")
          await dockSwitches(false)
          DesktopFollow.switchesOnForTests = true
          var restored = false
          ctx.onCleanup {
            DesktopFollow.switchesOnForTests = false
            if !restored { await dockSwitches(true) }
            if DesktopSpaces.desktops(of: w) != [home] { DesktopSpaces.move(w, to: home) }
            if DesktopSpaces.shown(with: home) != home { await MissionControlDesktops.step(toward: home, from: DesktopSpaces.shown(with: home), ctx) }
          }
          try await confirm(label, expected: { _ in app }, byClick: true, coverInFront: true, prepare: {
            await MissionControlDesktops.step(toward: away, from: home, ctx)
            try await ctx.waitUntil("\(label): the display on the other desktop", timeout: 5) { DesktopSpaces.shown(with: home) == away }
            try ctx.require(!w.isOnActiveSpace, "\(label): the main window off the desktop showing")
          })
          DesktopFollow.switchesOnForTests = false
          let now = DesktopSpaces.shown(with: home), on = DesktopSpaces.desktops(of: w)
          ctx.expect(now == away && on == [away], "\(label): the window comes to the person's desktop",
                     "desktop \(now), the person's \(away), the window's first \(home); the main window on \(on)")
          _ = await ctx.poll(timeout: 3) { !(w.childWindows ?? []).isEmpty }
          let kids = w.childWindows ?? []
          ctx.expect(!kids.isEmpty && kids.allSatisfy { $0.isVisible && $0.isOnActiveSpace },
                     "\(label): the page's own window came with it, shown on this desktop",
                     "\(kids.count) child windows, \(kids.filter(\.isVisible).count) shown, \(kids.filter(\.isOnActiveSpace).count) here")
          await enginesWithWindow(label)
          let page = try ctx.unwrap(app.mainPaneTab.flatMap { d.e2eBrowser(tabID: $0.id.uuidString) }, "\(label): the subpage's browser")
          let seen = await ctx.poll(timeout: 2) { (try? await ctx.js(page, "document.visibilityState")) == .string("visible") }
          ctx.expect(seen, "\(label): the page is visible to itself (document.visibilityState)")
          await dockSwitches(true)
          restored = true
        }
      }
    }

    // A link that launches Dew: the launched Dew (its own profile) shows the link's mini-window, the main window behind
    // Finder's; a click on a target=_blank link in the page and Return answer "Open subpage?" Yes there.
    s.test("mini-window: \"Open subpage?\" answered Yes in the mini-window of a link that launched Dew brings its main window forward with the keyboard",
           timeout: 120, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      try await OrderCase.make(ctx).coldLaunchSubpage()
    }
  }
}

/// The window server's desktops (SkyLight; test-only): the active one, another ordinary desktop of the same display, a
/// window's desktops, and moving one of Dew's windows to a desktop.
@MainActor enum DesktopSpaces {
  private typealias Connection = @convention(c) () -> Int32
  private typealias Active = @convention(c) (Int32) -> UInt64
  private typealias DisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
  private typealias SpacesForWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
  private typealias Move = @convention(c) (Int32, CFArray, UInt64) -> Void
  private static let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)
  private static func symbol<T>(_ name: String, _: T.Type) -> T? { sky.flatMap { dlsym($0, name) }.map { unsafeBitCast($0, to: T.self) } }
  private static var connection: Int32 { symbol("SLSMainConnectionID", Connection.self)?() ?? 0 }

  /// The desktop showing on the display that has the keyboard: another display's once another app's window there is in
  /// front (a test Mac's other displays). For where the person is on a window's display, `shown(with:)`.
  static func active() -> UInt64 { symbol("SLSGetActiveSpace", Active.self)?(connection) ?? 0 }

  /// The desktop showing on the display whose desktop `space` is (`active()` where SkyLight doesn't say).
  static func shown(with space: UInt64) -> UInt64 {
    guard let copy = symbol("SLSCopyManagedDisplaySpaces", DisplaySpaces.self),
          let displays = copy(connection)?.takeRetainedValue() as? [[String: Any]] else { return active() }
    for display in displays {
      let spaces = (display["Spaces"] as? [[String: Any]]) ?? []
      guard spaces.contains(where: { ($0["ManagedSpaceID"] as? NSNumber)?.uint64Value == space }) else { continue }
      return ((display["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? NSNumber)?.uint64Value ?? active()
    }
    return active()
  }

  /// The ordinary desktops of the display whose desktop `current` is, in their order.
  static func ordered(containing current: UInt64) -> [UInt64] {
    guard let copy = symbol("SLSCopyManagedDisplaySpaces", DisplaySpaces.self),
          let displays = copy(connection)?.takeRetainedValue() as? [[String: Any]] else { return [] }
    for display in displays {
      let spaces = (display["Spaces"] as? [[String: Any]]) ?? []
      let ids = spaces.filter { (($0["type"] as? Int) ?? 0) == 0 }.compactMap { ($0["ManagedSpaceID"] as? NSNumber)?.uint64Value }
      if ids.contains(current) { return ids }
    }
    return []
  }

  /// An ordinary desktop (not a full-screen one) on the display whose desktop `current` is, other than `current`.
  static func other(than current: UInt64) -> UInt64? {
    guard let copy = symbol("SLSCopyManagedDisplaySpaces", DisplaySpaces.self),
          let displays = copy(connection)?.takeRetainedValue() as? [[String: Any]] else { return nil }
    for display in displays {
      let spaces = (display["Spaces"] as? [[String: Any]]) ?? []
      let ids = spaces.filter { (($0["type"] as? Int) ?? 0) == 0 }.compactMap { ($0["ManagedSpaceID"] as? NSNumber)?.uint64Value }
      if ids.contains(current) { return ids.first { $0 != current } }
    }
    return nil
  }

  /// Each display's desktops (ManagedSpaceID:type) and the one it shows, for a test's log.
  static func layout() -> String {
    guard let copy = symbol("SLSCopyManagedDisplaySpaces", DisplaySpaces.self),
          let displays = copy(connection)?.takeRetainedValue() as? [[String: Any]] else { return "no SkyLight" }
    return displays.map { display in
      let spaces = ((display["Spaces"] as? [[String: Any]]) ?? []).map { "\(($0["ManagedSpaceID"] as? NSNumber)?.uint64Value ?? 0):\(($0["type"] as? Int) ?? -1)" }
      let shown = ((display["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? NSNumber)?.uint64Value ?? 0
      return "[\(spaces.joined(separator: " ")) shown \(shown)]"
    }.joined(separator: " ")
  }

  static func desktops(of window: NSWindow) -> [UInt64] { desktops(ofWindows: [window.windowNumber]) }

  /// The desktops another process's ordinary windows are on (a `CoverWindow`'s).
  static func desktops(ofProcess pid: Int32) -> [UInt64] {
    let all = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]) ?? []
    let mine = all.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
    return desktops(ofWindows: mine.compactMap { $0[kCGWindowNumber as String] as? Int })
  }

  /// Another app's window (`cover`) in front on the desktop showing on `window`'s display, where the person is.
  static func requireInFront(_ cover: CoverWindow, near window: NSWindow, _ label: String, _ ctx: E2EContext) async throws {
    let showing = shown(with: desktops(of: window).first ?? active())
    let there = await ctx.poll(timeout: 3) {
      desktops(ofProcess: cover.pid) == [showing] && NSWorkspace.shared.frontmostApplication?.processIdentifier == cover.pid
    }
    try ctx.require(there, "\(label): the other app's window in front on the person's desktop",
                    "on \(desktops(ofProcess: cover.pid)), the person's \(showing), front \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none")")
  }

  private static func desktops(ofWindows numbers: [Int]) -> [UInt64] {
    guard !numbers.isEmpty, let copy = symbol("SLSCopySpacesForWindows", SpacesForWindows.self) else { return [] }
    return ((copy(connection, 0x7, numbers.map { NSNumber(value: $0) } as CFArray)?.takeRetainedValue() as? [NSNumber]) ?? []).map(\.uint64Value)
  }

  static func move(_ window: NSWindow, to space: UInt64) {
    symbol("SLSMoveWindowsToManagedSpace", Move.self)?(connection, [NSNumber(value: window.windowNumber)] as CFArray, space)
  }
}

/// A window's full-screen transitions still under way (its will/did notifications).
@MainActor final class FullScreenTransitions {
  private(set) var inFlight = 0
  private var tokens: [NSObjectProtocol] = []

  init(_ window: NSWindow) {
    for (name, delta) in [(NSWindow.willEnterFullScreenNotification, 1), (NSWindow.didEnterFullScreenNotification, -1),
                          (NSWindow.willExitFullScreenNotification, 1), (NSWindow.didExitFullScreenNotification, -1)] {
      tokens.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { if let self { self.inFlight = max(0, self.inFlight + delta) } }
      })
    }
  }

  func stop() {
    tokens.forEach(NotificationCenter.default.removeObserver)
    tokens = []
  }
}

extension OrderCase {
  /// The link's page measured in a mini-window of this Dew (where the target=_blank link lies from the window's top left),
  /// then the same link launching another Dew: its link clicked and "Open subpage?" answered by real events.
  func coldLaunchSubpage() async throws {
    // Where the link lies in a link's mini-window, from its top left (the page and its header are laid out from there).
    try await finderInFront("measure")
    let measured = try link("measure", path: "/popup/links.html")
    let (mini, tab) = try await openMini("measure", measured) { try UISuites.launchServicesOpen(["-a", dew, measured.absoluteString]) }
    let b = try ctx.unwrap(d.e2eBrowser(tabID: tab.id.uuidString), "measure: its page's browser")
    _ = try await ctx.waitForJS(b, "document.readyState === 'complete' && !!document.getElementById('blank-opener')", timeout: 10)
    let point = try await ctx.windowPoint(for: "#blank-opener", handle: b)
    let offset = CGPoint(x: point.x, y: mini.frame.height - point.y)
    ctx.log("the link lies \(offset) from the mini-window's top left (window \(mini.frame.size))")
    try await close("measure", tab)

    let root = FileManager.default.temporaryDirectory.appendingPathComponent("dew-subpage-cold-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    var copy: NSRunningApplication?
    ctx.onCleanup {
      if let copy, !copy.isTerminated {
        copy.terminate()
        _ = await self.ctx.poll(timeout: 8) { copy.isTerminated }
        if !copy.isTerminated { copy.forceTerminate() }
      }
      try? FileManager.default.removeItem(at: root)
    }
    let args = ["--args", "-ApplePersistenceIgnoreState", "YES", "--use-mock-keychain", "--passwords-test-store",
                "--user-data-dir=\(root.appendingPathComponent("profile").path)", "--settings-in-profile", "--dew-api=http://127.0.0.1:9/mock-api",
                "--skip-onboarding", "--skip-intro"]
    func launched() -> NSRunningApplication? {
      NSWorkspace.shared.runningApplications.first { $0.processIdentifier != own && $0.bundleURL?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL }
    }
    /// The launched Dew's windows on screen at the normal level, front to back (global, top-left).
    func windows(_ pid: pid_t) -> [(number: Int, bounds: CGRect)] {
      let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
      return list.compactMap { info in
        guard info[kCGWindowOwnerPID as String] as? pid_t == pid, (info[kCGWindowLayer as String] as? Int) == 0, (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
              let number = info[kCGWindowNumber as String] as? Int, let bounds = info[kCGWindowBounds as String],
              let rect = CGRect(dictionaryRepresentation: bounds as! CFDictionary) else { return nil }
        return (number, rect)
      }
    }
    try await finderInFront("cold", activate: true)
    let url = try link("cold-subpage", path: "/popup/links.html")
    try UISuites.launchServicesOpen(["-n", "-a", dew, url.absoluteString] + args)
    _ = await ctx.poll(timeout: 15) { launched() != nil }
    let started = try ctx.unwrap(launched(), "cold: the launched Dew")
    copy = started
    let pid = started.processIdentifier
    var main: Int?
    var miniRect: CGRect?
    _ = await ctx.poll(timeout: 15) {
      let shown = windows(pid)
      main = shown.first { $0.bounds.width >= 1000 && $0.bounds.height >= 700 }?.number
      miniRect = shown.first.flatMap { $0.number != main && $0.bounds.width < 1000 ? $0.bounds : nil }
      return main != nil && miniRect != nil && started.isActive
    }
    let mainNumber = try ctx.unwrap(main, "cold: the launched Dew's main window")
    let miniBounds = try ctx.unwrap(miniRect, "cold: the launched Dew's mini-window, in front")
    extra[mainNumber] = "launched main"
    // Its page loads (nothing of it can be read from here): the fixture is local.
    await ctx.sleep(4)
    ctx.log("cold before: \(order().joined(separator: " > ")); its mini-window \(miniBounds)")
    if let screen = w.screen { ctx.captureScreen(screen, "cold-subpage-before") }
    let clickAt = CGPoint(x: miniBounds.minX + offset.x, y: miniBounds.minY + offset.y)
    let source = CGEventSource(stateID: .hidSystemState)
    E2ERealInput.post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: clickAt, mouseButton: .left))
    await ctx.sleep(0.3)
    E2ERealInput.post(CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: clickAt, mouseButton: .left))
    await ctx.sleep(0.08)
    E2ERealInput.post(CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: clickAt, mouseButton: .left))
    await ctx.sleep(1.5)
    if let screen = w.screen { ctx.captureScreen(screen, "cold-subpage-asked") }
    let miniNumber = windows(pid).first { $0.bounds == miniBounds }?.number
    begin()
    hid(36)  // Return: "Close popout & open subpage"
    let gone = await ctx.poll(timeout: 3) { !windows(pid).contains { $0.number == miniNumber } }
    let forward = await ctx.poll(timeout: 3) {
      started.isActive && WindowOrderSampler.showing().first.map { $0.pid == pid && $0.number == mainNumber } == true
    }
    await ctx.sleep(0.5)
    finish("cold: answered")
    if let screen = w.screen { ctx.captureScreen(screen, "cold-subpage-after") }
    ctx.log("cold after: \(order().joined(separator: " > "))")
    ctx.expect(gone, "cold: Return answers \"Open subpage?\" Yes, the mini-window closes (the click reached the link)")
    ctx.expect(forward, "cold: the launched Dew's main window comes in front of every window, Dew active",
               "active \(started.isActive), front app \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "none"), \(order().joined(separator: " > "))")
    started.terminate()
    _ = await ctx.poll(timeout: 10) { started.isTerminated }
    if !started.isTerminated { started.forceTerminate() }
    copy = nil
  }
}

/// Desktops the way a person changes them (test-only): Mission Control's "add desktop" button, through Accessibility, and
/// ⌃← / ⌃→ (Mission Control's own shortcuts, on by default), posted to the window server.
@MainActor enum MissionControlDesktops {
  private static func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
  }

  private static func addButton(in element: AXUIElement, depth: Int = 0) -> AXUIElement? {
    guard depth < 12 else { return nil }
    let label = [kAXDescriptionAttribute, kAXTitleAttribute, kAXIdentifierAttribute]
      .compactMap { attribute(element, $0) as? String }.joined(separator: " ").lowercased()
    if attribute(element, kAXRoleAttribute) as? String == kAXButtonRole as String, label.contains("add desktop") { return element }
    for child in attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
      if let found = addButton(in: child, depth: depth + 1) { return found }
    }
    return nil
  }

  private static func toggleMissionControl() {
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-a", "Mission Control"]
    try? open.run()
    open.waitUntilExit()
  }

  /// One more desktop on the display showing: Mission Control opened, its "add desktop" pressed, closed again.
  static func addDesktop() {
    toggleMissionControl()
    defer { toggleMissionControl(); usleep(1_000_000) }
    let owners = ["com.apple.dock", "com.apple.WindowManager"].compactMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }
    for _ in 0..<20 {
      usleep(250_000)
      for owner in owners {
        if let button = addButton(in: AXUIElementCreateApplication(owner.processIdentifier)) {
          AXUIElementPerformAction(button, kAXPressAction as CFString)
          usleep(1_000_000)
          return
        }
      }
    }
  }

  /// ⌃→ (or ⌃← when `to` comes before `from` among the display's desktops), once, then a moment for the switch.
  static func step(toward to: UInt64, from: UInt64, _ ctx: E2EContext) async {
    let order = DesktopSpaces.ordered(containing: from)
    let right = (order.firstIndex(of: to) ?? 0) > (order.firstIndex(of: from) ?? 0)
    let source = CGEventSource(stateID: .hidSystemState)
    for down in [true, false] {
      let event = CGEvent(keyboardEventSource: source, virtualKey: right ? 0x7C : 0x7B, keyDown: down)
      event?.flags = [.maskControl, .maskSecondaryFn, .maskNumericPad]
      E2ERealInput.post(event)
    }
    // ⌃ let go: the arrow's flags left the window server holding it, and every click after was a ⌃-click (a right click
    // to Chromium).
    let release = CGEvent(keyboardEventSource: source, virtualKey: 0x3B, keyDown: false)
    release?.flags = []
    E2ERealInput.post(release)
    _ = await ctx.poll(timeout: 3) { DesktopSpaces.shown(with: to) == to }
    await ctx.sleep(0.5)
  }
}
