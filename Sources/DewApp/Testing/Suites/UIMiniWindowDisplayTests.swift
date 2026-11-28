#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Found: ⌥⌘N's bar opened on an external display (the pointer's), but what was picked in it opened
/// in a mini-window on the laptop's: `NSWindow.center()` centres a window not yet shown on the main display. A second
/// display comes from `E2EVirtualDisplay`; the pointer is moved onto it, as the bar opens on the pointer's display. Another
/// app is in front, as in the report: with Dew active, `center()` took the bar's display (the key window's) for the
/// first pick. The checks are steps of their own once Dew is in front again (the other app was only before them).
extension UISuites {
  func addMiniWindowDisplayTests(_ s: E2ESuite) {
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
      @MainActor func warp(to point: NSPoint) { CGWarpMouseCursorPosition(CGPoint(x: point.x, y: primary.frame.maxY - point.y)) }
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
    }
  }
}
