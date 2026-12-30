#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Found: ⌥⌘N's bar opened on an external display (the pointer's), but what was picked in it opened
/// in a mini-window on the laptop's: `NSWindow.center()` centers a window not yet shown on the main display. A second
/// display comes from `E2EVirtualDisplay`; the pointer is moved onto it, as the bar opens on the pointer's display. Another
/// app is in front, as in the report: with Dew active, `center()` took the bar's display (the key window's) for the
/// first pick. The checks are steps of their own once Dew is in front again (the other app was only before them).
extension UISuites {
  func addMiniWindowDisplayTests(_ s: E2ESuite) {
    s.test("mini-window: a page dragged out onto another display opens there, where it's let go, with the main window key on its own",
           requires: [.shellDriver, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Displays", tree: [("A", []), ("B", [])])
      try await ctx.clickRow(d, w, t["A"])
      try await ctx.waitUntil("A displayed", timeout: 3) { ctx.isDisplayed(d, w, t["A"]) }
      guard let display = E2EVirtualDisplay() else { try ctx.envBlocked("macOS made no virtual display (CGVirtualDisplay)") }
      ctx.onCleanup {
        if let page = app.library.allTabs.first(where: { $0.id.uuidString == t["B"] }), page.liveState.miniWindowID != nil {
          app.effects.returnFromMiniWindow(page)
        }
        display.remove()
        _ = await ctx.poll(timeout: 5) { display.screen == nil }
      }
      try await ctx.waitUntil("the second display is listed", timeout: 5) { display.screen != nil }
      let external = try ctx.unwrap(display.screen, "second display")
      try ctx.require(!MiniWindowRegistry.isOn(external, w.screen), "the main window is on another display")
      w.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("the main window is key", timeout: 3) { w.isKeyWindow }
      await ctx.sleep(0.5)

      let src = try ctx.unwrap(await ctx.rowFrame(d, t["B"]), "row B")
      let g = await E2EDragGesture.begin(at: NSPoint(x: src.minX + src.width * 0.3, y: src.midY), in: w)
      await g.move(to: NSPoint(x: g.position.x + 14, y: g.position.y - 14), duration: 0.08)
      try await ctx.waitUntil("drag started", timeout: 1.5) { d.e2eDragProjection() != nil }
      let point = NSPoint(x: external.visibleFrame.midX + 40, y: external.visibleFrame.maxY - 60)
      await g.move(to: w.convertPoint(fromScreen: point), duration: 0.35)
      await g.hover(0.1)
      ctx.expect(w.isKeyWindow, "the main window has the keyboard as it's let go")
      await g.release()
      try await ctx.waitUntil("mini-window opened for B", timeout: 3) { d.e2eMiniWindow(tabID: t["B"]) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: t["B"]), "B's mini-window")
      ctx.env.registerOwnWindow(mini)
      ctx.expect(MiniWindowRegistry.isOn(external, mini.screen), "on the display it was let go on", "mini-window \(mini.frame), display \(external.frame)")
      ctx.expectOpened(mini, at: point, "B's mini-window")
    }

    s.test("mini-window: ⌥⌘N's bar on another display opens what's picked on that display; back on the laptop's, there; a link from another app clicked again on the other display moves its mini-window there",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let finder = try ctx.unwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first, "Finder")
      guard let display = E2EVirtualDisplay() else { try ctx.envBlocked("macOS made no virtual display (CGVirtualDisplay)") }
      ctx.onCleanup {
        display.remove()
        _ = await ctx.poll(timeout: 5) { display.screen == nil }
      }
      try await ctx.waitUntil("the second display is listed", timeout: 5) { display.screen != nil }
      let external = try ctx.unwrap(display.screen, "second display")
      let laptop = try ctx.unwrap(w.screen, "the main window's display")
      try ctx.require(!MiniWindowRegistry.isOn(external, laptop), "the main window is on another display",
                      "external \(NSStringFromRect(external.frame)), laptop \(NSStringFromRect(laptop.frame))")
      ctx.log("external \(NSStringFromRect(external.frame)), laptop \(NSStringFromRect(laptop.frame))")

      // The bar opens on the pointer's display: the real cursor goes there (a warp: no permission, Dew active).
      let primary = try ctx.unwrap(NSScreen.screens.first, "primary display")
      let pointer = NSEvent.mouseLocation
      @MainActor func warp(to point: NSPoint) { E2ERealInput.warp(CGPoint(x: point.x, y: primary.frame.maxY - point.y)) }
      ctx.onCleanup { warp(to: pointer) }
      @MainActor func barShown() -> Bool {
        guard let panel = delegate.quickSearch.window else { return false }
        return delegate.quickSearch.isShown && panel.isKeyWindow && system.env.modals.modal?.isQuickSearch == true
          && panel.firstResponder is NSTextView
      }
      ctx.onCleanup {
        delegate.quickSearch.hide()
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
      }

      /// The pointer onto `screen`, another app in front, the bar shown there, `url` typed and picked: its mini-window,
      /// Dew in front again with the main window key.
      @MainActor func pick(_ url: URL, on screen: NSScreen, _ name: String) async throws -> NSWindow {
        warp(to: NSPoint(x: screen.frame.midX, y: screen.frame.midY))
        try await ctx.waitUntil("the pointer is on the \(name) display", timeout: 3) { NSMouseInRect(NSEvent.mouseLocation, screen.frame, false) }
        finder.activate()
        try await ctx.waitUntil("another app is in front (\(name))", timeout: 5) { !NSApp.isActive }
        await ctx.sleep(0.3)
        delegate.showQuickSearch(personAsked: true)
        try await ctx.waitUntil("the bar shows (\(name))", timeout: 3) { barShown() }
        let panel = try ctx.unwrap(delegate.quickSearch.window, "panel")
        ctx.env.registerOwnWindow(panel)
        ctx.expect(MiniWindowRegistry.isOn(screen, panel.screen), "the bar is on the \(name) display",
                   "panel \(NSStringFromRect(panel.frame))")
        await E2EInput.type(url.absoluteString, in: panel)
        await E2EInput.press(.returnKey, in: panel)
        try await ctx.waitUntil("the address opens in a mini-window (\(name))", timeout: 5) { app.effects.miniWindowTabs.contains { $0.url == url } }
        let tab = try ctx.unwrap(app.effects.miniWindowTabs.first { $0.url == url }, "page")
        ctx.onCleanup { app.actions.removeTab(tab, canUndo: false) }
        let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tab.id.uuidString), "mini-window")
        ctx.env.registerOwnWindow(mini)
        try await ctx.waitUntil("the panel is gone (\(name))", timeout: 3) { !delegate.quickSearch.isShown }
        try await ctx.waitUntil("Dew comes forward with it (\(name))", timeout: 5) { NSApp.isActive }
        w.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("the main window is key again (\(name))", timeout: 3) { NSApp.isActive && w.isKeyWindow }
        // Past `E2EFocusAttribution.margin`: the checks after it sent no input with the other app in front, so a wrong
        // display is a failure, not ENV.
        await ctx.sleep(0.5)
        return mini
      }

      let first = try await pick(try ctx.fixture("/theme/blue.html", ["via": "display-\(UUID().uuidString.prefix(8))"]), on: external, "second")
      try await ctx.step("the mini-window opened on the bar's display") {
        ctx.expect(MiniWindowRegistry.isOn(external, first.screen) && external.visibleFrame.contains(first.frame),
                   "the mini-window opens on the bar's display", "mini-window \(NSStringFromRect(first.frame))")
      }

      // Back on the laptop's display: the next one opens there, not by the last one.
      let second = try await pick(try ctx.fixture("/theme/blue.html", ["via": "laptop-\(UUID().uuidString.prefix(8))"]), on: laptop, "laptop")
      try await ctx.step("the next one opened on the laptop's display") {
        ctx.expect(MiniWindowRegistry.isOn(laptop, second.screen) && laptop.visibleFrame.contains(second.frame),
                   "the next one opens on the laptop's display, not where the last one was", "mini-window \(NSStringFromRect(second.frame))")
      }

      // A link clicked in another app with the pointer on the second display, then the same link with it on the laptop's:
      // one mini-window, which moves to the display in use.
      let link = try ctx.fixture("/theme/blue.html", ["via": "link-\(UUID().uuidString.prefix(8))"])
      guard !OpenInWorkspaceUseCase.externalLinkPlan(for: link, in: app.library).closePopOut else {
        ctx.log("this profile opens links from other apps in the main window: no link steps")
        return
      }
      // A link opened with the keyboard opens on the display of the front window of the app it came from
      // (`LinkSourceDisplay`); Finder may show one of its own. Here Finder shows none, so a link goes by the
      // pointer however it was opened, until the steps that say how and give Finder a window.
      LinkSourceDisplay.windowsForTests = []
      ctx.onCleanup {
        LinkSourceDisplay.windowsForTests = nil
        LinkSourceDisplay.inputForTests = nil
      }
      /// The pointer onto `screen`, another app in front, `link` opened from it: its mini-window, Dew in front.
      @MainActor func click(on screen: NSScreen, _ name: String) async throws -> NSWindow {
        warp(to: NSPoint(x: screen.frame.midX, y: screen.frame.midY))
        try await ctx.waitUntil("the pointer is on the \(name) display (link)", timeout: 3) { NSMouseInRect(NSEvent.mouseLocation, screen.frame, false) }
        finder.activate()
        try await ctx.waitUntil("another app is in front (link, \(name))", timeout: 5) { !NSApp.isActive }
        await ctx.sleep(0.3)
        delegate.open(link)
        try await ctx.waitUntil("the link's mini-window is open (\(name))", timeout: 5) {
          app.effects.miniWindows.externalTabs.contains { $0.url == link }
        }
        let tab = try ctx.unwrap(app.effects.miniWindows.externalTabs.first { $0.url == link }, "the link's page")
        let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tab.id.uuidString), "its mini-window")
        ctx.env.registerOwnWindow(mini)
        try await ctx.waitUntil("Dew comes forward with it (link, \(name))", timeout: 5) { NSApp.isActive }
        w.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("the main window is key again (link, \(name))", timeout: 3) { NSApp.isActive && w.isKeyWindow }
        // Past `E2EFocusAttribution.margin`, as for the picks: a wrong display is a failure, not ENV.
        await ctx.sleep(0.5)
        return mini
      }
      let clicked = try await click(on: external, "second")
      if let tab = app.effects.miniWindows.externalTabs.first(where: { $0.url == link }) {
        ctx.onCleanup { app.actions.removeTab(tab, canUndo: false) }
      }
      try await ctx.step("the link's mini-window opened on the display it was clicked on") {
        ctx.expect(MiniWindowRegistry.isOn(external, clicked.screen) && external.visibleFrame.contains(clicked.frame),
                   "on the second display", "mini-window \(NSStringFromRect(clicked.frame))")
      }
      let again = try await click(on: laptop, "laptop")
      try await ctx.step("the same link from the laptop's display moved its mini-window there") {
        ctx.expect(again === clicked, "the same mini-window, not a second one")
        ctx.expectEqual(app.effects.miniWindows.externalTabs.filter { $0.url == link }.count, 1, "one mini-window for the link")
        ctx.expect(MiniWindowRegistry.isOn(laptop, again.screen) && laptop.visibleFrame.contains(again.frame),
                   "now on the laptop's display", "mini-window \(NSStringFromRect(again.frame))")
      }

      // Reported: macOS makes Dew the active app for a link (its main window key, on the laptop's display) before the
      // link's Apple Event reaches it; the main window's display won over the one the link was clicked on. Clicked, as a
      // menu bar item's menu is, with the app in front showing its window on the laptop's display: the pointer's.
      let early = try ctx.fixture("/theme/blue.html", ["via": "active-\(UUID().uuidString.prefix(8))"])
      warp(to: NSPoint(x: external.frame.midX, y: external.frame.midY))
      try await ctx.waitUntil("the pointer is on the second display (made active)", timeout: 3) { NSMouseInRect(NSEvent.mouseLocation, external.frame, false) }
      finder.activate()
      try await ctx.waitUntil("another app is in front (made active)", timeout: 5) { !NSApp.isActive }
      await ctx.sleep(0.3)
      // As macOS does for a link (plain `activate()` is refused after a few rounds; Dew's own request is granted).
      MiniWindowRegistry.requestActivation()
      try await ctx.waitUntil("Dew is made active, the main window key", timeout: 5) { NSApp.isActive && w.isKeyWindow }
      let finderOnLaptop = NSRect(x: laptop.visibleFrame.minX + 100, y: laptop.visibleFrame.minY + 100, width: 800, height: 500)
      LinkSourceDisplay.windowsForTests = [LinkDisplay.Window(pid: finder.processIdentifier, frame: finderOnLaptop)]
      LinkSourceDisplay.inputForTests = .click
      delegate.open(early)
      LinkSourceDisplay.windowsForTests = []
      LinkSourceDisplay.inputForTests = nil
      try await ctx.waitUntil("its mini-window is open (made active)", timeout: 5) { app.effects.miniWindows.externalTabs.contains { $0.url == early } }
      let earlyTab = try ctx.unwrap(app.effects.miniWindows.externalTabs.first { $0.url == early }, "its page")
      ctx.onCleanup { app.actions.removeTab(earlyTab, canUndo: false) }
      let earlyMini = try ctx.unwrap(d.e2eMiniWindow(tabID: earlyTab.id.uuidString), "its mini-window")
      ctx.env.registerOwnWindow(earlyMini)
      try await ctx.step("a link clicked with Dew already made active for it opens where it was clicked, not by the front app's window") {
        ctx.expect(MiniWindowRegistry.isOn(external, earlyMini.screen) && external.visibleFrame.contains(earlyMini.frame),
                   "on the second display, not the main window's or the front app's window's", "mini-window \(NSStringFromRect(earlyMini.frame))")
      }
      w.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("the main window is key again (made active)", timeout: 3) { NSApp.isActive && w.isKeyWindow }

      // Opened with the keyboard in a window on the second display, the pointer left on the laptop's, Dew made active
      // for it: the window's display.
      let typed = try ctx.fixture("/theme/blue.html", ["via": "typed-\(UUID().uuidString.prefix(8))"])
      warp(to: NSPoint(x: laptop.frame.midX, y: laptop.frame.midY))
      try await ctx.waitUntil("the pointer is on the laptop's display (typed)", timeout: 3) { NSMouseInRect(NSEvent.mouseLocation, laptop.frame, false) }
      finder.activate()
      try await ctx.waitUntil("another app is in front (typed)", timeout: 5) { !NSApp.isActive }
      await ctx.sleep(0.3)
      let finderWindow = NSRect(x: external.visibleFrame.minX + 100, y: external.visibleFrame.minY + 100, width: 800, height: 500)
      LinkSourceDisplay.windowsForTests = [LinkDisplay.Window(pid: finder.processIdentifier, frame: finderWindow)]
      MiniWindowRegistry.requestActivation()
      try await ctx.waitUntil("Dew is made active, the main window key (typed)", timeout: 5) { NSApp.isActive && w.isKeyWindow }
      LinkSourceDisplay.inputForTests = .keys
      delegate.open(typed)
      LinkSourceDisplay.windowsForTests = []
      LinkSourceDisplay.inputForTests = nil
      try await ctx.waitUntil("its mini-window is open (typed)", timeout: 5) { app.effects.miniWindows.externalTabs.contains { $0.url == typed } }
      let typedTab = try ctx.unwrap(app.effects.miniWindows.externalTabs.first { $0.url == typed }, "its page")
      ctx.onCleanup { app.actions.removeTab(typedTab, canUndo: false) }
      let typedMini = try ctx.unwrap(d.e2eMiniWindow(tabID: typedTab.id.uuidString), "its mini-window")
      ctx.env.registerOwnWindow(typedMini)
      try await ctx.step("a link opened with the keyboard opens on the display of the window it came from") {
        ctx.expect(MiniWindowRegistry.isOn(external, typedMini.screen) && external.visibleFrame.contains(typedMini.frame),
                   "on the second display, where the window is", "mini-window \(NSStringFromRect(typedMini.frame))")
      }
      w.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("the main window is key again (typed)", timeout: 3) { NSApp.isActive && w.isKeyWindow }

      // Through LaunchServices, as a link from another app comes (`open`, with Finder in front): whichever way macOS
      // orders Dew's activation and the link, it opens on the pointer's display. The order seen is logged.
      let viaOpen = try ctx.fixture("/theme/blue.html", ["via": "open-\(UUID().uuidString.prefix(8))"])
      warp(to: NSPoint(x: external.frame.midX, y: external.frame.midY))
      try await ctx.waitUntil("the pointer is on the second display (open)", timeout: 3) { NSMouseInRect(NSEvent.mouseLocation, external.frame, false) }
      finder.activate()
      try await ctx.waitUntil("another app is in front (open)", timeout: 5) { !NSApp.isActive }
      await ctx.sleep(0.3)
      let open = Process()
      open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
      open.arguments = ["-a", Bundle.main.bundleURL.path, viaOpen.absoluteString]
      try open.run()
      var activeFirst: Bool?
      _ = await ctx.poll(timeout: 5, interval: 0.005) {
        let opened = app.effects.miniWindows.externalTabs.contains { $0.url == viaOpen }
        if activeFirst == nil, NSApp.isActive || opened { activeFirst = !opened }
        return opened
      }
      ctx.log("open: Dew \(activeFirst == true ? "was made active before" : "became active after") the link reached it")
      let openTab = try ctx.unwrap(app.effects.miniWindows.externalTabs.first { $0.url == viaOpen }, "the opened link's page")
      ctx.onCleanup { app.actions.removeTab(openTab, canUndo: false) }
      let openMini = try ctx.unwrap(d.e2eMiniWindow(tabID: openTab.id.uuidString), "its mini-window")
      ctx.env.registerOwnWindow(openMini)
      try await ctx.waitUntil("Dew comes forward with it (open)", timeout: 5) { NSApp.isActive }
      await ctx.sleep(0.5)
      try await ctx.step("a link opened through LaunchServices opens on the pointer's display") {
        ctx.expect(MiniWindowRegistry.isOn(external, openMini.screen) && external.visibleFrame.contains(openMini.frame),
                   "on the second display", "mini-window \(NSStringFromRect(openMini.frame))")
      }
    }
  }
}
