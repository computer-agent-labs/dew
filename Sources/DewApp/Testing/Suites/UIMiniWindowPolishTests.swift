#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The mini-window design: the main window's title pill
/// (back / forward in it, a click edits the address there), the window's lights always, ✓ next to the way back (the
/// pop-in icon for a page from the sidebar; "Keep in <workspace>" + ⌄ for a link from another app, M opening the list),
/// a one-time tip for links from other apps, and ⌥⌘N from other apps: Lazy Search floating alone, what's picked
/// opening in a mini-window.
/// The page with that id (the live model, not a snapshot).
@MainActor private func page(_ id: String) -> BrowserTab? {
  UUID(uuidString: id).flatMap { (NSApp.delegate as? AppDelegate)?.appState?.findTab($0) }
}

/// Back to the main window if it's still in a mini-window (cleanup).
@MainActor private func returnPage(_ id: String) {
  guard let tab = page(id) else { return }
  (NSApp.delegate as? AppDelegate)?.appState?.effects.returnFromMiniWindow(tab)
}

/// A "get URL" Apple event to this app, as another app sends one to open a link in the default browser.
@MainActor func sendGetURL(_ url: URL) throws {
  let event = NSAppleEventDescriptor(eventClass: AEEventClass(kInternetEventClass), eventID: AEEventID(kAEGetURL),
                                     targetDescriptor: NSAppleEventDescriptor(processIdentifier: ProcessInfo.processInfo.processIdentifier),
                                     returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
  event.setParam(NSAppleEventDescriptor(string: url.absoluteString), forKeyword: keyDirectObject)
  _ = try event.sendEvent(options: [.noReply], timeout: 5)
}

/// What macOS does while a mini-window opens from another app, logged for the diagnosis: Dew
/// becoming active (or not), which window takes the keyboard and becomes main, and the window order every 50 ms.
@MainActor private final class FrontTrace {
  private let ctx: E2EContext
  private let label: String
  private let start = ProcessInfo.processInfo.systemUptime
  private var observers: [NSObjectProtocol] = []
  private var sampler: Task<Void, Never>?

  init(_ ctx: E2EContext, _ label: String) {
    self.ctx = ctx
    self.label = label
    let center = NotificationCenter.default
    let names: [(Notification.Name, String)] = [
      (NSApplication.didBecomeActiveNotification, "app active"), (NSApplication.didResignActiveNotification, "app inactive"),
      (NSWindow.didBecomeKeyNotification, "key"), (NSWindow.didBecomeMainNotification, "main"), (NSWindow.didResignKeyNotification, "resign key"),
    ]
    for (notification, what) in names {
      observers.append(center.addObserver(forName: notification, object: nil, queue: .main) { [weak self] note in
        let window = note.object as? NSWindow
        MainActor.assumeIsolated { self?.line("\(what) \(Self.name(window))") }
      })
    }
    line("start; front app \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"), key \(Self.name(NSApp.keyWindow))")
    sampler = Task { @MainActor [weak self] in
      var last = ""
      while !Task.isCancelled, self != nil {
        let order = NSApp.orderedWindows.filter(\.isVisible).prefix(3).map { Self.name($0) }.joined(separator: " > ")
        let now = "order \(order); active \(NSApp.isActive); key \(Self.name(NSApp.keyWindow))"
        if now != last { self?.line(now); last = now }
        try? await Task.sleep(nanoseconds: 50_000_000)
      }
    }
  }

  private static func name(_ window: NSWindow?) -> String {
    guard let window else { return "none" }
    if window is QuickSearchNSPanel { return "quickSearch" }
    if window is MiniWindow { return "mini" }
    return "\(type(of: window))#\(window.windowNumber)"
  }

  private func line(_ what: String) {
    ctx.log(String(format: "front[%@] +%.0f ms %@", label, (ProcessInfo.processInfo.systemUptime - start) * 1000, what))
  }

  func finish() {
    sampler?.cancel()
    observers.forEach { NotificationCenter.default.removeObserver($0) }
    observers = []
  }
}

extension UISuites {
  func addMiniWindowPolishTests(_ s: E2ESuite) {
    s.test("mini-window: back and forward sit in the title pill, in the main window and in a mini-window; ✓ then the pop-in icon, no ⌄",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let ids = try await ctx.workspace(d, "Pill", tree: [("t", [])], urls: [try ctx.fixture("/theme/red.html")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let browser = try await ctx.readyBrowser(d, w, tabID)
      _ = try await browser.evaluateJavaScript("history.pushState({}, '', '/theme/red.html?step=2')")
      try await ctx.waitUntil("back shows", timeout: 3) { E2EViewFrames.frame("topbar.back", in: w) != nil }
      let back = try ctx.unwrap(E2EViewFrames.frame("topbar.back", in: w), "back")
      let pill = try ctx.unwrap(E2EViewFrames.frame("topbar.titleBar", in: w), "title pill")
      ctx.expect(pill.contains(NSPoint(x: back.midX, y: back.midY)), "the main window's back is in its pill",
                 "back \(NSStringFromRect(back)), pill \(NSStringFromRect(pill))")

      await d.e2eOpenMiniWindow(tabID: tabID)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: tabID) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tabID), "mini-window")
      ctx.env.registerOwnWindow(mini)
      ctx.onCleanup { returnPage(tabID) }
      mini.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("the mini-window's back", timeout: 3) { E2EViewFrames.frame("miniWindow.back", in: mini) != nil }
      let miniBack = try ctx.unwrap(E2EViewFrames.frame("miniWindow.back", in: mini), "mini back")
      let miniPill = try ctx.unwrap(E2EViewFrames.frame("miniWindow.titleBar.\(tabID)", in: mini), "mini pill")
      ctx.expect(miniPill.contains(NSPoint(x: miniBack.midX, y: miniBack.midY)), "the mini-window's back is in its pill")
      ctx.expect(E2EViewFrames.frame("miniWindow.trafficLights.close", in: mini) != nil, "the window's lights")
      let done = try ctx.unwrap(E2EViewFrames.frame("miniWindow.done.\(tabID)", in: mini), "✓")
      let popIn = try ctx.unwrap(E2EViewFrames.frame("miniWindow.popOutExit.\(tabID)", in: mini), "pop-in icon")
      ctx.expect(done.maxX <= popIn.minX + 1 && popIn.minX - done.maxX < 6, "✓ just left of the pop-in icon",
                 "\(NSStringFromRect(done)) \(NSStringFromRect(popIn))")
      ctx.expect(E2EViewFrames.frame("miniWindow.openIn.list.\(tabID)", in: mini) == nil, "no ⌄ for a page from the sidebar")
      ctx.expect(E2EViewFrames.frame("miniWindow.openIn.\(tabID)", in: mini) == nil, "no \"Keep in\" either")
      try await self.windowAtRest(ctx, "the mini-window's header drawn", in: mini)
      ctx.capture(mini, "mini-window-popped-out-header")
    }

    // An address with `%0A` in its query, the website address shown ("Show website address"): drawn decoded, the line
    // break kept as `%0A`, on one line in the mini-window's title bar and the main window's, not as lines spilling out of
    // the bar. The page has no <title>: the engine names it by its address, and that name is on one line too.
    s.test("mini-window: an address with line breaks in it shows on one line in the title bar, there and in the main window",
           requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let showsURL = app.preferences.showURLInTitleBar
      ctx.onCleanup { app.preferences.showURLInTitleBar = showsURL }
      app.preferences.showURLInTitleBar = true
      let base = try ctx.fixture("/titles/untitled.html")
      let url = try ctx.unwrap(URL(string: base.absoluteString + "?q=first%20line%0Asecond%20line%0Athird%20line&n=2"), "address")
      let ids = try await ctx.workspace(d, "Lines", tree: [("t", [])], urls: [url])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      let tab = try ctx.unwrap(page(tabID), "page")
      try await ctx.clickRow(d, w, tabID)
      _ = try await ctx.readyBrowser(d, w, tabID)
      try await ctx.waitUntil("the engine names the page by its address", timeout: 10) { tab.title?.contains("first") == true }
      ctx.log("the page's own title has \(tab.title?.filter(\.isNewline).count ?? 0) line breaks")
      @MainActor func oneLine(_ name: String, _ text: String?) {
        ctx.expect(text?.contains(where: \.isNewline) == false, "\(name) on one line", text.map { $0.debugDescription } ?? "none")
      }
      oneLine("the title bar's title", tab.drawnTitle)
      oneLine("the sidebar row's title", tab.titleForTabRow)
      oneLine("the window's title", tab.titleForWindow)
      @MainActor func wordsFit(_ id: String, in window: NSWindow, row: String) {
        guard let words = E2EViewFrames.frame(id, in: window), let pill = E2EViewFrames.frame(row, in: window) else {
          ctx.expect(false, "\(id) and \(row) show")
          return
        }
        ctx.expect(words.minY >= pill.minY - 0.5 && words.maxY <= pill.maxY + 0.5, "\(id): the words sit inside their row",
                   "words \(NSStringFromRect(words)), row \(NSStringFromRect(pill))")
      }
      try await self.windowAtRest(ctx, "the title pill drawn", in: w)
      wordsFit("topbar.titleWords.\(tabID)", in: w, row: "topbar.titleBar")
      ctx.capture(w, "title-line-breaks-main-window")

      await d.e2eOpenMiniWindow(tabID: tabID)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: tabID) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tabID), "mini-window")
      ctx.env.registerOwnWindow(mini)
      ctx.onCleanup { returnPage(tabID) }
      mini.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("the mini-window's title", timeout: 3) { E2EViewFrames.frame("miniWindow.titleWords.\(tabID)", in: mini) != nil }
      try await self.windowAtRest(ctx, "the mini-window's title drawn", in: mini)
      wordsFit("miniWindow.titleWords.\(tabID)", in: mini, row: "miniWindow.titleBar.\(tabID)")
      ctx.capture(mini, "title-line-breaks-mini-window")
    }

    // A tester couldn't find a mini-window behind another window: AppKit leaves an untitled window out of
    // the Window menu, the Dock icon's window list and Mission Control's names.
    s.test("mini-window: named after its page in the Window menu, following the page's title; gone from it once returned",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let ids = try await ctx.workspace(d, "Named", tree: [("t", [])], urls: [try ctx.fixture("/theme/red.html")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let browser = try await ctx.readyBrowser(d, w, tabID)
      let tab = try ctx.unwrap(page(tabID), "page")
      try await ctx.waitUntil("the page has its title", timeout: 3) { tab.title == "Theme red" }
      @MainActor func listed(_ title: String) -> Bool { NSApp.windowsMenu?.items.contains { $0.title == title } == true }

      await d.e2eOpenMiniWindow(tabID: tabID)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: tabID) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tabID), "mini-window")
      ctx.env.registerOwnWindow(mini)
      ctx.onCleanup { returnPage(tabID) }
      try await ctx.waitUntil("listed by the page's title", timeout: 3) { mini.title == "Theme red" && listed("Theme red") }
      ctx.expect(mini.titleVisibility == .hidden, "the title stays off screen")

      let token = "Renamed \(Int.random(in: 10000...99999))"
      _ = try await ctx.js(browser, "(document.title = '\(token)', 1)")
      try await ctx.waitUntil("follows the page's new title", timeout: 3) { mini.title == token && listed(token) }
      ctx.expect(!listed("Theme red"), "the old title isn't listed")

      returnPage(tabID)
      try await ctx.waitUntil("closed", timeout: 3) { d.e2eMiniWindow(tabID: tabID) == nil }
      try await ctx.waitUntil("its entry goes with it", timeout: 3) { !listed(token) }
    }

    s.test("mini-window: clicking the title pill edits the address in the mini-window; ↩ loads it there; ⌥Space opens it again",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let ids = try await ctx.workspace(d, "Edit here", tree: [("t", [])], urls: [try ctx.fixture("/theme/red.html")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      _ = try await ctx.readyBrowser(d, w, tabID)
      let id = try ctx.unwrap(UUID(uuidString: tabID), "id")
      await d.e2eOpenMiniWindow(tabID: tabID)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: tabID) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tabID), "mini-window")
      ctx.env.registerOwnWindow(mini)
      ctx.onCleanup {
        system.env.modals.dismiss()
        returnPage(tabID)
      }
      mini.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("the mini-window is key", timeout: 3) { mini.isKeyWindow }

      let pill = try ctx.unwrap(E2EViewFrames.frame("miniWindow.titleBar.\(tabID)", in: mini), "pill")
      await E2EInput.hover(to: NSPoint(x: pill.midX, y: pill.midY), in: mini)
      await E2EInput.click(at: NSPoint(x: pill.midX, y: pill.midY), in: mini)
      try await ctx.waitUntil("the bar shows in the mini-window", timeout: 3) {
        system.env.modals.modal?.isLazySearch == true && system.env.modals.showingInMiniWindowTabID == id
      }
      ctx.expect(!CommandModalLayer.showsContent(system.env.modals), "not in the main window")
      try await ctx.waitUntil("the bar's field has the keyboard", timeout: 3) { mini.firstResponder is NSTextView }
      try await self.windowAtRest(ctx, "the bar in the mini-window", in: mini)
      ctx.capture(mini, "mini-window-edit-address")

      let blue = try ctx.fixture("/theme/blue.html")
      await E2EInput.press("a", modifiers: .command, in: mini)
      await E2EInput.type(blue.absoluteString, in: mini)
      await E2EInput.press(.returnKey, in: mini)
      try await ctx.waitUntil("the page loads the address in the mini-window", timeout: 10) {
        page(tabID)?.url?.path == "/theme/blue.html" && d.e2eMiniWindow(tabID: tabID) != nil
      }
      try await ctx.waitUntil("the bar closes", timeout: 3) { system.env.modals.modal == nil }
      let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "browser")
      ctx.expect(browser.view.window === mini, "the page is still in the mini-window")

      await E2EInput.press(" ", modifiers: .option, in: mini)
      try await ctx.waitUntil("⌥Space: the bar shows in the mini-window again", timeout: 3) {
        system.env.modals.modal?.isLazySearch == true && system.env.modals.showingInMiniWindowTabID == id
      }
      await E2EInput.press(.escape, in: mini)
      try await ctx.waitUntil("Esc closes it", timeout: 3) { system.env.modals.modal == nil }
      ctx.expect(d.e2eMiniWindow(tabID: tabID) != nil, "the mini-window stays")
    }

    // ⌘K and ⌘, from a mini-window open over the browser window bring that window forward with the keyboard (it
    // stayed behind, dimmed, with the typing going to the mini-window); a cancel goes back.
    s.test("mini-window: ⌘K and ⌘, bring the browser window forward with the keyboard; Esc gives it back to the mini-window",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let ids = try await ctx.workspace(d, "Forward", tree: [("t", [])], urls: [try ctx.fixture("/theme/red.html")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      _ = try await ctx.readyBrowser(d, w, tabID)
      await d.e2eOpenMiniWindow(tabID: tabID)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: tabID) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tabID), "mini-window")
      ctx.env.registerOwnWindow(mini)
      ctx.onCleanup {
        system.env.modals.dismiss()
        returnPage(tabID)
      }
      @MainActor func miniKey() async throws {
        mini.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("the mini-window is key", timeout: 3) { mini.isKeyWindow }
      }
      try await miniKey()

      // ⌘K, as the menu bar's Command Line item runs it for a mini-window (⌘K isn't one of the mini-window's own keys).
      system.env.performMenuCommand(.lazySearchCommands, keyEvent: nil)
      try await ctx.waitUntil("the command bar shows in the browser window", timeout: 3) {
        system.env.modals.modal?.isLazySearch == true && CommandModalLayer.showsContent(system.env.modals)
      }
      try await self.windowAtRest(ctx, "the bar in the browser window", in: w)
      if let screen = w.screen { ctx.captureScreen(screen, "mini-window-cmd-k-browser-window") }
      try await ctx.waitUntil("the browser window has the keyboard, in front of the mini-window", timeout: 3) {
        w.isKeyWindow && (NSApp.orderedWindows.firstIndex(of: w) ?? .max) < (NSApp.orderedWindows.firstIndex(of: mini) ?? .max)
      }
      try await ctx.waitUntil("the bar's field takes the typing", timeout: 3) {
        (w.firstResponder as? NSTextView).map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
      }
      await E2EInput.type("zq", in: w)
      try await ctx.waitUntil("typed into the bar", timeout: 3) {
        (w.firstResponder as? NSTextView)?.string == "zq"
      }
      ctx.expect(d.e2eMiniWindow(tabID: tabID) != nil, "the mini-window stays open")
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Esc closes the bar", timeout: 3) { system.env.modals.modal == nil }
      try await ctx.waitUntil("Esc: the mini-window has the keyboard again", timeout: 3) { mini.isKeyWindow }

      // ⌘, (one of the mini-window's own keys): Settings in the browser window, which comes forward; Esc goes back.
      system.env.run(.accountPreferences, keyboardShortcut: true)
      try await ctx.waitUntil("Settings shows in the browser window", timeout: 3) {
        if case .accountPreferences? = system.env.modals.modal { return CommandModalLayer.showsContent(system.env.modals) }
        return false
      }
      try await ctx.waitUntil("⌘,: the browser window has the keyboard", timeout: 3) { w.isKeyWindow }
      try await self.windowAtRest(ctx, "Settings in the browser window", in: w)
      if let screen = w.screen { ctx.captureScreen(screen, "mini-window-settings-browser-window") }
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Esc closes Settings", timeout: 3) { system.env.modals.modal == nil }
      try await ctx.waitUntil("Esc: the mini-window has the keyboard again", timeout: 3) { mini.isKeyWindow }

      // ⌘, again, then away to the mini-window and back: the way back is forgotten, Esc only closes Settings.
      system.env.run(.accountPreferences, keyboardShortcut: true)
      try await ctx.waitUntil("⌘, again: the browser window has the keyboard", timeout: 3) {
        if case .accountPreferences? = system.env.modals.modal { return w.isKeyWindow }
        return false
      }
      try await miniKey()
      w.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("back in the browser window, Settings still up", timeout: 3) {
        if case .accountPreferences? = system.env.modals.modal { return w.isKeyWindow }
        return false
      }
      ctx.expect(system.env.modals.presentedFromMiniWindowTabID == nil, "leaving the browser window forgot the way back")
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Esc closes Settings", timeout: 3) { system.env.modals.modal == nil }
      _ = await ctx.poll(timeout: 0.4) { !w.isKeyWindow || mini.isKeyWindow }
      ctx.expect(w.isKeyWindow && !mini.isKeyWindow, "Esc after leaving and coming back: the browser window keeps the keyboard")
      ctx.expect((NSApp.orderedWindows.firstIndex(of: w) ?? .max) < (NSApp.orderedWindows.firstIndex(of: mini) ?? .max),
                 "Esc after leaving and coming back: the browser window stays in front of the mini-window")
      try await miniKey()

      // ⌘, again, then a Dew popover over Settings opened and closed (as a Settings list's menu or the password
      // generator: its panel takes the keyboard and gives it back). That isn't leaving the window: Esc still goes back.
      system.env.run(.accountPreferences, keyboardShortcut: true)
      try await ctx.waitUntil("⌘, a third time: the browser window has the keyboard", timeout: 3) {
        if case .accountPreferences? = system.env.modals.modal { return w.isKeyWindow && CommandModalLayer.showsContent(system.env.modals) }
        return false
      }
      try await self.windowAtRest(ctx, "Settings in the browser window again", in: w)
      @MainActor func settingsView(in view: NSView) -> NSView? {
        if view.accessibilityIdentifier() == "preferences" { return view }
        return view.subviews.lazy.compactMap(settingsView(in:)).first
      }
      let content = try ctx.unwrap(w.contentView, "content")
      let anchor = try ctx.unwrap(settingsView(in: content), "Settings")
      let popover = DewPopover()
      popover.behavior = .transient
      let inside = NSViewController()
      inside.view = NSView(frame: NSRect(x: 0, y: 0, width: 160, height: 80))
      popover.contentViewController = inside
      popover.contentSize = inside.view.frame.size
      popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
      try await ctx.waitUntil("the popover over Settings has the keyboard", timeout: 3) { NSApp.keyWindow?.parent === w }
      if let shown = NSApp.keyWindow { try await self.windowAtRest(ctx, "the popover over Settings shown", in: shown) }
      popover.close()
      try await ctx.waitUntil("closed: the browser window has the keyboard again", timeout: 3) { w.isKeyWindow }
      _ = await ctx.poll(timeout: 0.3) { system.env.modals.presentedFromMiniWindowTabID == nil }
      ctx.expect(system.env.modals.presentedFromMiniWindowTabID != nil, "a popover over Settings isn't leaving the window")
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Esc closes Settings", timeout: 3) { system.env.modals.modal == nil }
      try await ctx.waitUntil("Esc after a popover over Settings: the mini-window has the keyboard again", timeout: 3) { mini.isKeyWindow }

      // Something that acted (here, the bar closed by its own pick path rather than a cancel): the browser window keeps it.
      system.env.performMenuCommand(.lazySearchCommands, keyEvent: nil)
      try await ctx.waitUntil("⌘K again: the browser window has the keyboard", timeout: 3) { w.isKeyWindow && system.env.modals.modal != nil }
      system.env.modals.dismiss()
      _ = await ctx.poll(timeout: 0.3) { !w.isKeyWindow || mini.isKeyWindow }
      ctx.expect(w.isKeyWindow && !mini.isKeyWindow, "closed by a pick: the browser window keeps the keyboard")
    }

    s.test("mini-window: M opens a link's workspace list; typing filters it and ↩ moves the page there",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let marker = "Mlist \(UUID().uuidString.prefix(6))"
      let t = try await ctx.workspace(d, marker, tree: [("home", [])])
      // The link opens in the workspace in front: another than the target.
      _ = try await ctx.workspace(d, "List start", tree: [("front", [])])
      let (app, tab, mini) = try await ctx.externalMiniWindow(d, "/popup/links.html")
      let target = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "target workspace")
      let id = tab.id.uuidString
      // The header (not the page) has the keyboard: M is Dew's.
      mini.makeFirstResponder(nil)
      await E2EInput.press("m", in: mini)
      @MainActor func listWindow() -> NSWindow? {
        NSApp.windows.first { $0.isVisible && E2EViewFrames.frame("miniWindow.openIn.popover", in: $0) != nil }
      }
      try await ctx.waitUntil("M opens the workspace list", timeout: 3) { listWindow() != nil }
      let list = try ctx.unwrap(listWindow(), "list")
      ctx.env.registerOwnWindow(list)
      try await ctx.waitUntil("its filter has the keyboard", timeout: 3) { list.isKeyWindow && list.firstResponder is NSTextView }
      await E2EInput.type(String(marker.suffix(6)), in: list)
      try await self.windowAtRest(ctx, "the list filtered", in: list)
      ctx.capture(list, "mini-window-workspace-list-filtered")
      await E2EInput.press(.returnKey, in: list)
      try await ctx.waitUntil("↩ moved the page there and closed the mini-window", timeout: 3) {
        d.e2eMiniWindow(tabID: id) == nil && tab.workspace === target
      }
      try await ctx.waitUntil("shown there in the main window", timeout: 3) { app.currentWorkspace === target && d.e2eActiveTabID() == id }
      ctx.expect(w.isKeyWindow, "the main window is key")
    }

    s.test("mini-window: M does nothing in a page popped out from the sidebar",
           requires: [.shellDriver, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let ids = try await ctx.workspace(d, "No list", tree: [("t", [])])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      await d.e2eOpenMiniWindow(tabID: tabID)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: tabID) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tabID), "mini-window")
      ctx.env.registerOwnWindow(mini)
      ctx.onCleanup { returnPage(tabID) }
      mini.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("the mini-window is key", timeout: 3) { mini.isKeyWindow }
      mini.makeFirstResponder(nil)
      await E2EInput.press("m", in: mini)
      _ = await ctx.poll(timeout: 0.5) { (mini.windowController as? MiniWindowController)?.state.showWorkspaceList == true }
      ctx.expect((mini.windowController as? MiniWindowController)?.state.showWorkspaceList == false, "no workspace list")
      ctx.expect(E2EDrivers.commands?.e2ePresentedModalID == nil, "no Move page in the main window")
      ctx.expect(d.e2eMiniWindow(tabID: tabID) != nil, "the mini-window stays")
    }

    s.test("mini-window: Edit › Find Next, Find Previous and Find act on the mini-window's page, not the main window's",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let ids = try await ctx.workspace(d, "Find menu", tree: [("main", []), ("mini", [])],
                                        urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/find/words.html")])
      let mainID = try ctx.unwrap(ids["main"], "main page"), miniID = try ctx.unwrap(ids["mini"], "mini page")
      await d.e2eOpenMiniWindow(tabID: miniID)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: miniID) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: miniID), "mini-window")
      ctx.env.registerOwnWindow(mini)
      ctx.onCleanup { returnPage(miniID) }
      try await ctx.clickRow(d, w, mainID)
      try await ctx.waitUntil("main page shown", timeout: 3) { ctx.isDisplayed(d, w, mainID) }
      let mainTab = try ctx.unwrap(page(mainID), "main tab"), miniTab = try ctx.unwrap(page(miniID), "mini tab")
      for tab in [mainTab, miniTab] { tab.liveState.findQuery = "lantern"; tab.liveState.isFinding = false }
      ctx.onCleanup { for tab in [mainTab, miniTab] { tab.liveState.isFinding = false; tab.liveState.findQuery = "" } }
      try await ctx.waitUntil("the mini page's browser", timeout: 10) { d.e2eBrowser(tabID: miniID) != nil }
      let miniBrowser = try ctx.unwrap(d.e2eBrowser(tabID: miniID), "mini page's browser")
      try await ctx.waitForJS(miniBrowser, "window.__ready === true", timeout: 10)
      mini.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("the mini-window is key", timeout: 3) { mini.isKeyWindow }
      let delegate = try ctx.unwrap(ctx.runner.appDelegate, "app delegate")
      // Find Next opens the mini-window's find bar, whose search lands on the first match; with the bar open, Find
      // Previous steps back from it.
      delegate.findNext(nil)
      ctx.expect(miniTab.liveState.isFinding, "Find Next finds in the mini-window's page")
      ctx.expect(!mainTab.liveState.isFinding, "not in the main window's page")
      try await ctx.waitUntil("Find Next searched the mini page", timeout: 5) {
        miniTab.liveState.findResult?.isFinal == true && miniTab.liveState.findResult?.matchCount == 3
      }
      let ordinal = miniTab.liveState.findResult?.activeMatchOrdinal ?? 0
      delegate.findPrevious(nil)
      ctx.expect(miniTab.liveState.isFinding && !mainTab.liveState.isFinding, "Find Previous too")
      try await ctx.waitUntil("Find Previous stepped back in the mini page", timeout: 5) {
        miniTab.liveState.findResult?.isFinal == true && miniTab.liveState.findResult?.activeMatchOrdinal == (ordinal == 1 ? 3 : ordinal - 1)
      }
      ctx.expect(mainTab.liveState.findResult == nil, "nothing searched in the main window's page")
      miniTab.liveState.isFinding = false
      delegate.findInPage(nil)
      ctx.expect(miniTab.liveState.isFinding && !mainTab.liveState.isFinding, "Find too")
    }

    // Typing in the side page's find bar leaves the window's first responder outside both pages
    // (`focusedArea` is `.app`), so the menu's items must still follow the focused pane, not `activeTabID`.
    s.test("find: Edit › Find Next, Find Previous and Find from the side page's find bar act on the side page",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Find side", tree: [("main", [])], urls: [try ctx.fixture("/nav/a.html")])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      await d.e2eSelectWorkspace(id: ids.ws)
      let mainID = try ctx.unwrap(ids["main"], "main page")
      _ = try await ctx.readyBrowser(d, w, mainID)
      let mainTab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: mainID), "main id")), "main tab")
      let side = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/nav/c.html"), switchToTab: true,
                                                      displayInSideView: true), "side page")
      try await ctx.waitUntil("the split screen shows the side page", timeout: 10) {
        app.rightPanel.showing && d.e2eBrowser(tabID: side.id.uuidString)?.view.window === w
      }
      ctx.onCleanup {
        for tab in [mainTab, side] { tab.liveState.isFinding = false; tab.liveState.findQuery = "" }
        if app.rightPanel.showing { app.toggleSplitScreen() }
      }
      // A click into the side page.
      workspace.liveState.focusedOn = .secondary
      ctx.expect(app.focusedTab === side, "the side page is the focused pane")
      for tab in [mainTab, side] { tab.liveState.findQuery = "dew" }
      app.startFind(side.id)
      try await ctx.waitUntil("the side page's find bar has the typing focus", timeout: 3) {
        // The find field's area is its page's (`FindFieldRegistry`): the side page's.
        w.isKeyWindow && w.firstResponder is NSTextView && app.focusedArea == .secondary
      }
      let delegate = try ctx.unwrap(ctx.runner.appDelegate, "app delegate")
      delegate.findNext(nil)
      ctx.expect(side.liveState.isFinding, "Find Next finds in the side page")
      ctx.expect(!mainTab.liveState.isFinding, "not in the main page")
      delegate.findPrevious(nil)
      ctx.expect(!mainTab.liveState.isFinding, "Find Previous doesn't find in the main page")
      delegate.findInPage(nil)
      ctx.expect(side.liveState.isFinding && !mainTab.liveState.isFinding, "Find stays on the side page")
    }

    s.test("mini-window: after Reset tips, the first link from another app shows the tip once; × dismisses it",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tipsOn = app.preferences.enableNudges
      ctx.onCleanup {
        app.preferences.enableNudges = tipsOn
        app.tips.markSeen(.miniWindowLinks)
      }
      app.preferences.enableNudges = true
      app.performBackendAction(.resetNudges)
      ctx.expect(app.toasts.toasts.contains { $0.title == "Tips will show again" }, "Reset tips says so")
      ctx.expect(app.tips.shouldShow(.miniWindowLinks), "the tip shows again")

      let (_, tab, mini) = try await ctx.externalMiniWindow(d, "/popup/links.html")
      let id = tab.id.uuidString
      try await ctx.waitUntil("the tip shows", timeout: 3) { E2EViewFrames.frame("miniWindow.tip.\(id)", in: mini) != nil }
      try await self.windowAtRest(ctx, "the tip shown", in: mini)
      ctx.capture(mini, "mini-window-external-tip")
      let dismiss = try await ctx.visibleControl("miniWindow.tip.dismiss", in: mini, "×")
      await E2EInput.click(at: NSPoint(x: dismiss.midX, y: dismiss.midY), in: mini)
      try await ctx.waitUntil("× dismisses it", timeout: 3) { E2EViewFrames.frame("miniWindow.tip.\(id)", in: mini) == nil }
      ctx.expect(app.tips.isSeen(.miniWindowLinks), "remembered as shown")

      let (_, second, secondMini) = try await ctx.externalMiniWindow(d, "/popup/links.html")
      _ = await ctx.poll(timeout: 0.5) { E2EViewFrames.frame("miniWindow.tip.\(second.id.uuidString)", in: secondMini) != nil }
      ctx.expect(E2EViewFrames.frame("miniWindow.tip.\(second.id.uuidString)", in: secondMini) == nil, "not again")
    }

    s.test("tips: Reset tips turns Tips on, says so and shows the mini-window tip again; with Tips off no tip shows, and none is marked seen; a click notes the active day",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tipsOn = app.preferences.enableNudges
      ctx.onCleanup {
        app.preferences.enableNudges = tipsOn
        app.tips.markSeen(.miniWindowLinks)
      }
      app.tips.markSeen(.miniWindowLinks)
      app.preferences.enableNudges = false
      app.performBackendAction(.resetNudges)
      ctx.expect(app.preferences.enableNudges, "Reset tips turns Tips back on")
      try await ctx.waitUntil("“Tips will show again”", timeout: 3) { app.toasts.visibleToasts.contains { $0.title == "Tips will show again" } }
      try await self.windowAtRest(ctx, "the toast slid in", in: w)
      ctx.capture(w, "reset-tips-toast")
      ctx.expect(app.tips.shouldShow(.miniWindowLinks), "every tip shows again")

      // The person's own input notes the account's active day (a launch doesn't); `dew ui`'s doesn't either.
      app.tips.forgetActiveDayForTesting()
      let content = try ctx.unwrap(w.contentView, "content view")
      let middle = NSPoint(x: content.bounds.midX, y: content.bounds.midY)
      WindowInput.asDew {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
          if let e = E2EInput.mouseEvent(type, at: middle, in: w) { E2EInput.dispatch(e) }
        }
      }
      _ = await ctx.poll(timeout: 0.2) { app.tips.stored.active != nil }
      ctx.expect(app.tips.stored.active == nil, "dew ui's click isn't the person's use")
      await E2EInput.click(at: middle, in: w)
      _ = await ctx.poll(timeout: 1) { app.tips.stored.active != nil }
      let active = app.tips.stored.active.map { Date(timeIntervalSince1970: $0) }
      ctx.expect(active.map { Calendar.current.isDateInToday($0) } == true, "a click notes today")

      app.preferences.enableNudges = false
      let (_, tab, mini) = try await ctx.externalMiniWindow(d, "/popup/links.html", makeKey: false)
      _ = await ctx.poll(timeout: 0.5) { E2EViewFrames.frame("miniWindow.tip.\(tab.id.uuidString)", in: mini) != nil }
      ctx.expect(E2EViewFrames.frame("miniWindow.tip.\(tab.id.uuidString)", in: mini) == nil, "Tips off: no tip")
      ctx.expect(!app.tips.isSeen(.miniWindowLinks), "and it isn't marked seen")
    }

    s.test("mini-window: the first-link tip steps aside while a card is over the page; it's back when the card goes",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, _) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let tipsOn = app.preferences.enableNudges
      ctx.onCleanup {
        app.preferences.enableNudges = tipsOn
        app.tips.markSeen(.miniWindowLinks)
      }
      app.preferences.enableNudges = true
      app.tips.resetAll()

      let (_, tab, mini) = try await ctx.externalMiniWindow(d, "/popup/opener.html", makeKey: false)
      let questions = PageCards.presenter(for: tab.id)
      let b = try ctx.unwrap(d.e2eBrowser(tabID: tab.id.uuidString), "page browser")
      let id = tab.id.uuidString
      try await ctx.waitUntil("the tip shows", timeout: 3) { E2EViewFrames.frame("miniWindow.tip.\(id)", in: mini) != nil }
      // The tip can show before the page has loaded: a click then misses the button, or finds no page to run JS in.
      try await ctx.waitForJS(b, "document.readyState === 'complete' && window.__ready === true", timeout: 15)

      await E2EInput.click(at: try await ctx.windowPoint(for: "#open-manual", handle: b), in: mini)
      try await ctx.waitUntil("the pop-up's card shows", timeout: 5) { questions.current?.isPopup == true }
      try await ctx.waitUntil("the tip steps aside", timeout: 3) { E2EViewFrames.frame("miniWindow.tip.\(id)", in: mini) == nil }
      try await self.windowAtRest(ctx, "the card without the tip", in: mini)
      ctx.capture(mini, "mini-window-card-no-tip")

      guard case .popup(let handle, _)? = questions.current else { try ctx.fail("no pop-up to close") }
      app.runtime.closePopup(handle)
      questions.dismissPopup(browserID: handle.id)
      try await ctx.waitUntil("the card goes", timeout: 5) { questions.current == nil }
      try await ctx.waitUntil("the tip is back", timeout: 3) { E2EViewFrames.frame("miniWindow.tip.\(id)", in: mini) != nil }
    }

    s.test("mini-window: ⌥⌘N's quick search: the bar floats alone; Esc opens nothing; an address opens in a mini-window",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      ctx.expect(!QuickSearchHotKey.isEnabled, "no system hot key in a test run")
      ctx.onCleanup { delegate.quickSearch.hide() }
      @MainActor func pageCount() -> Int { app.library.workspaces.reduce(0) { $0 + $1.tabs.count } }
      @MainActor func barShown() -> Bool {
        guard let panel = delegate.quickSearch.window else { return false }
        return delegate.quickSearch.isShown && panel.isKeyWindow && system.env.modals.modal?.isQuickSearch == true
          && panel.firstResponder is NSTextView
      }
      let pages = pageCount(), minis = app.effects.miniWindowTabs.count

      // Timings on the real profile.
      let shownAt = ProcessInfo.processInfo.systemUptime
      delegate.showQuickSearch(personAsked: true)
      ctx.metric("quick search: field typed in when show returns", barShown() ? 1 : 0, unit: "bool")
      try await ctx.waitUntil("the bar floats in its own panel, its field typed in", timeout: 3) { barShown() }
      ctx.metric("quick search: bar ready", (ProcessInfo.processInfo.systemUptime - shownAt) * 1000)
      let panel = try ctx.unwrap(delegate.quickSearch.window, "panel")
      ctx.env.registerOwnWindow(panel)
      // At the screen's top-right corner; the panel is the bar's size and
      // its shadow's (a panel of a fixed size cut the shadow off).
      if let visible = panel.screen?.visibleFrame {
        ctx.expect(abs(visible.maxX - panel.frame.maxX) < 1 && abs(visible.maxY - panel.frame.maxY) < 1,
                   "the bar sits at the screen's top-right corner", "panel \(NSStringFromRect(panel.frame)), screen \(NSStringFromRect(visible))")
      }
      let field = try ctx.unwrap(E2EViewFrames.frame("lazySearch.close", in: panel), "×")
      ctx.log("panel \(NSStringFromRect(panel.frame)), content \(NSStringFromRect(panel.contentView?.frame ?? .zero)), × \(NSStringFromRect(field)); bar \(String(describing: delegate.quickSearch.barSize))")
      let room = QuickSearchPanel.cornerInset + QuickSearchPanel.shadowRoom
      ctx.expect(abs(panel.frame.width - QuickSearchPanel.barWidth - room) < 1 && panel.frame.height >= QuickSearchPanel.fieldHeight + room
                   && (panel.contentView.map { $0.bounds.contains(NSPoint(x: field.midX, y: field.midY)) } ?? false),
                 "the panel is the bar's size and its shadow's", "panel \(NSStringFromRect(panel.frame)), × \(NSStringFromRect(field))")
      ctx.expect(!CommandModalLayer.showsContent(system.env.modals), "not in the main window")
      ctx.expect(app.effects.miniWindowTabs.count == minis, "no mini-window yet")
      try await self.windowAtRest(ctx, "the panel drawn", in: panel)
      ctx.capture(panel, "quick-search-panel")
      await E2EInput.press(.escape, in: panel)
      try await ctx.waitUntil("Esc closes it", timeout: 3) { !delegate.quickSearch.isShown && system.env.modals.modal == nil }
      ctx.expectEqual(pageCount(), pages, "nothing opened")

      // Its × closes it too.
      delegate.showQuickSearch(personAsked: true)
      try await ctx.waitUntil("shown again for the ×", timeout: 3) { barShown() }
      try await self.windowAtRest(ctx, "the panel shown again", in: panel)
      ctx.log("again: panel \(NSStringFromRect(panel.frame)), content \(NSStringFromRect(panel.contentView?.frame ?? .zero)); bar \(String(describing: delegate.quickSearch.barSize))")
      let close = try await ctx.visibleControl("lazySearch.close", in: panel, "×")
      await E2EInput.hover(to: NSPoint(x: close.midX, y: close.midY), in: panel)
      await E2EInput.click(at: NSPoint(x: close.midX, y: close.midY), in: panel)
      try await ctx.waitUntil("× closes it", timeout: 3) { !delegate.quickSearch.isShown && system.env.modals.modal == nil }
      // And ⌘W (a borderless panel refuses `performClose` unless it's routed).
      delegate.showQuickSearch(personAsked: true)
      try await ctx.waitUntil("shown again for ⌘W", timeout: 3) { barShown() }
      await E2EInput.press("w", modifiers: .command, in: panel)
      try await ctx.waitUntil("⌘W closes it", timeout: 3) { !delegate.quickSearch.isShown && system.env.modals.modal == nil }
      ctx.expectEqual(pageCount(), pages, "still nothing opened")
      ctx.expectEqual(pageCount(), pages, "nothing opened")
      ctx.expectEqual(app.effects.miniWindowTabs.count, minis, "no mini-window")

      delegate.showQuickSearch(personAsked: true)
      // Typed at once, as the keys follow ⌥⌘N: no letter is lost while the bar opens.
      let url = try ctx.fixture("/theme/blue.html", ["via": "quick-\(UUID().uuidString.prefix(8))"])
      await E2EInput.type(url.absoluteString, in: panel)
      ctx.expectEqual(system.currentLazySearchModel?.searchText ?? "", url.absoluteString, "every letter typed right after it opened")
      let pickedAt = ProcessInfo.processInfo.systemUptime
      await E2EInput.press(.returnKey, in: panel)
      try await ctx.waitUntil("the address opens in a mini-window", timeout: 5) { app.effects.miniWindowTabs.contains { $0.url == url } }
      ctx.metric("quick search: ↩ to the mini-window", (ProcessInfo.processInfo.systemUptime - pickedAt) * 1000)
      let tab = try ctx.unwrap(app.effects.miniWindowTabs.first { $0.url == url }, "page")
      ctx.onCleanup { app.actions.removeTab(tab, canUndo: false) }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tab.id.uuidString), "mini-window")
      ctx.env.registerOwnWindow(mini)
      ctx.expect((mini.windowController as? MiniWindowController)?.state.external == true, "a link's kind: \"Keep in <workspace>\"")
      try await ctx.waitUntil("the panel is gone", timeout: 3) { !delegate.quickSearch.isShown }
      _ = w
    }

    // Found in the AppKit app: ⌥⌘N's card opened with its left edge cut straight. The panel's view laid
    // the card out against the panel's size from before the panel took the card's (the 560 pt it's made at), and nothing
    // laid it out again, so the card sat past the panel's left edge. The card is whole in the panel at its first showing
    // (the panel at the size it's made at) and at the next (the size the last one left): the shadow's room left of it,
    // 12 pt from the panel's top-right corner.
    s.test("mini-window: ⌥⌘N's card sits whole in its panel, first showing and next, light and dark",
           requires: [.shellDriver]) { ctx in
      _ = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let look = NSApp.appearance
      ctx.onCleanup {
        delegate.quickSearch.hide()
        NSApp.appearance = look
      }
      let inset = QuickSearchPanel.cornerInset
      for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        NSApp.appearance = NSAppearance(named: appearance)
        try await ctx.waitUntil("the app in \(name)", timeout: 3) {
          NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == appearance
        }
        for showing in ["first", "next"] {
          if showing == "first", let panel = delegate.quickSearch.window {
            panel.setFrame(NSRect(origin: panel.frame.origin, size: CGSize(width: QuickSearchPanel.barWidth, height: QuickSearchPanel.fieldHeight)),
                           display: false)
          }
          delegate.showQuickSearch(personAsked: true)
          try await ctx.waitUntil("the bar shows (\(showing), \(name))", timeout: 3) {
            delegate.quickSearch.isShown && system.env.modals.modal?.isQuickSearch == true
          }
          let panel = try ctx.unwrap(delegate.quickSearch.window, "panel")
          ctx.env.registerOwnWindow(panel)
          // Its rows in, the panel at the card's size.
          _ = try await ctx.waitUntilSteady("the panel at the card's size (\(showing), \(name))", consecutiveReads: 6) { panel.frame }
          try await self.windowAtRest(ctx, "the card drawn (\(showing), \(name))", in: panel)
          let content = try ctx.unwrap(panel.contentView, "the panel's view").bounds
          let card = try ctx.unwrap(E2EViewFrames.frames("lazySearch.card", in: panel).first, "the card (\(showing), \(name))")
          let detail = "card \(NSStringFromRect(card)), panel's view \(NSStringFromRect(content)), panel \(NSStringFromRect(panel.frame))"
          ctx.log("\(showing), \(name): \(detail)")
          ctx.expect(abs(card.minX - QuickSearchPanel.shadowRoom) < 1, "the shadow's room left of the card (\(showing), \(name))", detail)
          ctx.expect(abs(content.maxX - inset - card.maxX) < 1 && abs(content.maxY - inset - card.maxY) < 1,
                     "the card 12 pt from the panel's top-right corner (\(showing), \(name))", detail)
          ctx.expect(content.insetBy(dx: -0.5, dy: -0.5).contains(card), "the card whole in the panel (\(showing), \(name))", detail)
          ctx.capture(panel, "quick-search-card-\(showing)-\(name)")
          delegate.quickSearch.hide()
          try await ctx.waitUntil("the bar closes (\(showing), \(name))", timeout: 3) {
            !delegate.quickSearch.isShown && system.env.modals.modal == nil
          }
        }
      }
    }

    s.test("mini-window: ⌥⌘N's bar takes the keyboard over another app without bringing Dew forward; a click away closes it",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      // Its own page in the main window, for the title pill (the one an earlier test showed is gone with its workspace).
      let ids = try await ctx.workspace(d, "Bar over", tree: [("t", [])], urls: [try ctx.fixture("/theme/red.html")])
      try await ctx.clickRow(d, w, try ctx.unwrap(ids["t"], "tab"))
      try await ctx.waitUntil("the title pill shows", timeout: 3) { E2EViewFrames.frame("topbar.titleBar", in: w) != nil }
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let finder = try ctx.unwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first, "Finder")
      ctx.onCleanup {
        delegate.quickSearch.hide()
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
      }
      // Found: a title-pill tip shown as another app came forward stayed up next to the bar.
      @MainActor func tipShown() -> Bool { NSApp.windows.contains { $0.isVisible && $0 is ToolTipWindow } }
      let pill = try ctx.unwrap(E2EViewFrames.frame("topbar.titleBar", in: w), "title pill")
      w.makeKeyAndOrderFront(nil)
      await E2EInput.hover(to: NSPoint(x: pill.midX, y: pill.midY), in: w)
      let tipBefore = await ctx.poll(timeout: 3) { tipShown() }
      ctx.log("pill tip before the other app came forward: \(tipBefore)")
      finder.activate()
      try await ctx.waitUntil("another app is in front", timeout: 5) { !NSApp.isActive }
      try await ctx.waitUntil("the tip went with Dew", timeout: 2) { !tipShown() }
      delegate.showQuickSearch(personAsked: true)
      try await ctx.waitUntil("the bar has the keyboard", timeout: 3) {
        delegate.quickSearch.window?.isKeyWindow == true && delegate.quickSearch.window?.firstResponder is NSTextView
      }
      // The panel holding the keyboard counts as active for AppKit; what matters is the app in front.
      ctx.expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == finder.processIdentifier,
                 "Dew isn't brought forward (the other app stays in front, Dew's windows behind it)",
                 NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none")
      ctx.expect(system.env.modals.modal?.isQuickSearch == true, "the bar")
      _ = await ctx.poll(timeout: 0.6) { tipShown() }
      ctx.expect(!tipShown(), "no Dew tip shows with the bar")
      // Where it shows on the desktop (the request): Dew's other windows made see-through for the shot, as the
      // app in front would cover them (the capture can't draw other apps' windows). Not ordered out: the last browser
      // window leaving the screen ends the app.
      let panel = try ctx.unwrap(delegate.quickSearch.window, "panel")
      if let screen = panel.screen {
        let others = NSApp.windows.filter { $0.isVisible && $0 !== panel && $0.alphaValue > 0 }
        others.forEach { $0.alphaValue = 0 }
        ctx.onCleanup { others.forEach { $0.alphaValue = 1 } }
        await ctx.sleep(0.4)  // the window server draws the desktop without them before the screen shot
        // The bar's own window, drawn in-process (`E2ECapture.drawnWindowImage`): a whole-screen capture raised macOS 27's
        // Screen Recording prompt and sealed the run INVALID. The desktop and the bar's glass backdrop aren't in it; the
        // shot is kept for a look, nothing reads it. A whole-screen shot: `--e2e-screen-capture` (`captureScreen`).
        ctx.capture(panel, "quick-search-on-desktop", drawn: true)
        ctx.captureScreen(screen, "quick-search-on-desktop-screen")
        await E2EInput.type("github", in: panel)
        await ctx.sleep(0.8)  // the bar's results for the typed text come in
        ctx.capture(panel, "quick-search-on-desktop-typed", drawn: true)
        ctx.captureScreen(screen, "quick-search-on-desktop-typed-screen")
        others.forEach { $0.alphaValue = 1 }
      }
      w.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("another window taking the keyboard closes it", timeout: 3) {
        !delegate.quickSearch.isShown && system.env.modals.modal == nil
      }
    }

    s.test("mini-window: one opened from another app comes to the front, Dew with it, over the main window (a link, a pick in ⌥⌘N's bar)",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      // The reported case: T3 Code in front (an Electron app); Finder where it isn't running.
      let other = try ctx.unwrap(["com.t3tools.t3code", "com.apple.finder"].lazy
        .compactMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }.first, "another app")
      ctx.log("in front: \(other.bundleIdentifier ?? "?")")
      ctx.onCleanup {
        delegate.quickSearch.hide()
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
      }
      @MainActor func inFront(_ mini: NSWindow) -> Bool {
        let order = NSApp.orderedWindows
        guard let miniAt = order.firstIndex(of: mini) else { return false }
        return NSApp.isActive && mini.isKeyWindow && order.firstIndex(of: w).map { miniAt < $0 } != false
          && NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
      }
      // As when the user goes to it: brought forward by Launch Services, not handed over by Dew.
      @MainActor func otherAppInFront() async throws {
        w.makeKeyAndOrderFront(nil)
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-b", other.bundleIdentifier ?? "com.apple.finder"]
        try open.run()
        try await ctx.waitUntil("another app is in front", timeout: 5) { !NSApp.isActive && NSWorkspace.shared.frontmostApplication == other }
        await ctx.sleep(1)  // the other app's activation settles
      }

      // A link from another app: the mini-window comes to the front.
      let link = try ctx.fixture("/theme/blue.html", ["via": "front-link-\(UUID().uuidString.prefix(8))"])
      if OpenInWorkspaceUseCase.externalLinkPlan(for: link, in: app.library).closePopOut {
        try ctx.skip("this profile opens links from other apps in the main window")
      }
      try await otherAppInFront()
      // As another app sends it (Dew as the default browser): a "get URL" Apple event, here to this test app itself.
      var trace = FrontTrace(ctx, "link")
      try sendGetURL(link)
      try await ctx.waitUntil("the link's mini-window is open", timeout: 3) { app.effects.miniWindowTabs.contains { $0.url == link } }
      let linkTab = try ctx.unwrap(app.effects.miniWindowTabs.first { $0.url == link }, "the link's page")
      ctx.onCleanup { app.actions.removeTab(linkTab, canUndo: false) }
      let linkMini = try ctx.unwrap(d.e2eMiniWindow(tabID: linkTab.id.uuidString), "the link's mini-window")
      ctx.env.registerOwnWindow(linkMini)
      let linkFront = await ctx.poll(timeout: 3) { inFront(linkMini) }
      // Still there once activation has settled (macOS brought the main window forward over it).
      _ = await ctx.poll(timeout: 0.6) { !inFront(linkMini) }
      trace.finish()
      ctx.expect(linkFront && inFront(linkMini), "the link's mini-window comes and stays in front with the keyboard, Dew in front")
      app.actions.removeTab(linkTab, canUndo: false)
      try await ctx.waitUntil("the link's mini-window closes", timeout: 3) { d.e2eMiniWindow(tabID: linkTab.id.uuidString) == nil }

      // A pick in ⌥⌘N's bar, shown over another app.
      try await otherAppInFront()
      delegate.showQuickSearch(personAsked: true)
      try await ctx.waitUntil("the bar has the keyboard", timeout: 3) {
        delegate.quickSearch.window?.isKeyWindow == true && delegate.quickSearch.window?.firstResponder is NSTextView
      }
      let panel = try ctx.unwrap(delegate.quickSearch.window, "panel")
      ctx.env.registerOwnWindow(panel)
      let picked = try ctx.fixture("/theme/blue.html", ["via": "front-bar-\(UUID().uuidString.prefix(8))"])
      await E2EInput.type(picked.absoluteString, in: panel)
      trace = FrontTrace(ctx, "pick")
      await E2EInput.press(.returnKey, in: panel)
      try await ctx.waitUntil("the address opens in a mini-window", timeout: 5) { app.effects.miniWindowTabs.contains { $0.url == picked } }
      let pickedTab = try ctx.unwrap(app.effects.miniWindowTabs.first { $0.url == picked }, "the picked page")
      ctx.onCleanup { app.actions.removeTab(pickedTab, canUndo: false) }
      let pickedMini = try ctx.unwrap(d.e2eMiniWindow(tabID: pickedTab.id.uuidString), "the picked page's mini-window")
      ctx.env.registerOwnWindow(pickedMini)
      let pickedFront = await ctx.poll(timeout: 3) { inFront(pickedMini) }
      _ = await ctx.poll(timeout: 0.6) { !inFront(pickedMini) }
      trace.finish()
      ctx.expect(pickedFront && inFront(pickedMini), "the picked page's mini-window comes and stays in front with the keyboard, Dew in front")
      ctx.expect(!delegate.quickSearch.isShown, "the bar is gone")
    }

    // Found: a page opened from ⌥⌘N's bar didn't have the keyboard: D marked the main window's page as
    // done, until a click on the mini-window.
    s.test("mini-window: a page picked in ⌥⌘N's bar over another app has the keyboard: mark as done acts on it, not the main window's page",
           timeout: 150, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let done = try ctx.unwrap(system.env.shortcuts.shortcuts(for: .doneMainPage).first, "mark as done's keys")
      let other = try ctx.unwrap(["com.t3tools.t3code", "com.apple.finder"].lazy
        .compactMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }.first, "another app")
      ctx.log("in front: \(other.bundleIdentifier ?? "?"); mark as done: \(done)")
      ctx.onCleanup {
        delegate.quickSearch.hide()
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
      }
      // An open page of another workspace (a pick that shows it in a mini-window), then the main window's own page.
      let sourceURL = try ctx.fixture("/theme/green.html", ["via": "pick-open-\(UUID().uuidString.prefix(8))"])
      let source = try await ctx.workspace(d, "Pick Source", tree: [("s", [])], urls: [sourceURL])
      let mainIDs = try await ctx.workspace(d, "Done Main", tree: [("m", []), ("o", [])], urls: [try ctx.fixture("/theme/red.html")])
      let mainID = try ctx.unwrap(mainIDs["m"], "main page")
      let otherID = try ctx.unwrap(mainIDs["o"], "a page for another mini-window")
      try await ctx.clickRow(d, w, mainID)
      _ = try await ctx.readyBrowser(d, w, mainID)
      let mainTab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: mainID), "id")), "main tab")
      @MainActor func isDone(_ tab: BrowserTab) -> Bool { tab.liveState.pendingDeletion || app.library.tab(withID: tab.id) == nil }

      @MainActor func otherAppInFront() async throws {
        w.makeKeyAndOrderFront(nil)
        // The other mini-window, when open, over the main window: it's the one that gets the keyboard back once the
        // picked page's closes.
        d.e2eMiniWindow(tabID: otherID)?.makeKeyAndOrderFront(nil)
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-b", other.bundleIdentifier ?? "com.apple.finder"]
        try open.run()
        try await ctx.waitUntil("another app is in front", timeout: 5) { !NSApp.isActive && NSWorkspace.shared.frontmostApplication == other }
        await ctx.sleep(1)  // the other app's activation settles
      }

      // D a moment after the page shows (a fixture's address, a page already open in another workspace), then D typed
      // right behind ↩: queued while the bar still has the keyboard,
      // it comes addressed to the window that had it then, as macOS addresses a key typed that fast — the bar, or the
      // main window (it had the keyboard between the bar and the mini-window). D twice, another mini-window behind: the
      // second D, once the first closed the picked page's mini-window, is neither the main window's page's nor the other
      // mini-window's.
      @MainActor func fixtureAddress() throws -> String {
        try ctx.fixture("/theme/blue.html", ["via": "pick-done-\(UUID().uuidString.prefix(8))"]).absoluteString
      }
      let cases: [(label: String, typed: String, pause: TimeInterval, fast: Bool, toMain: Bool, presses: Int)] = [
        ("address", try fixtureAddress(), 0.5, false, false, 1), ("open page", sourceURL.absoluteString, 0.5, false, false, 1),
        ("fast, 150 ms", try fixtureAddress(), 0.15, true, false, 1), ("fast", try fixtureAddress(), 0, true, false, 1),
        ("fast search", "dew browser mini window", 0, true, false, 1),
        ("fast, for the main window", try fixtureAddress(), 0, true, true, 1), ("fast, D twice", try fixtureAddress(), 0, true, false, 2),
      ]
      let otherTab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: otherID), "id")), "other tab")
      // Keys typed before the picked page's document is in are held for it, up to Dew's own wait for the page
      // (`ActivationStandIn.pageWait`), and go to whichever window has the keyboard when that ends: the window the
      // next case makes key, if a slow page still has them then.
      @MainActor func keysHeld() -> Bool { ActivationStandIn.isUp || ActivationStandIn.waitsForPage }
      let holdLimit = ActivationStandIn.linkWait + ActivationStandIn.pageWait + 1
      for (label, typed, pause, fast, toMain, presses) in cases {
        let settled = await ctx.poll(timeout: holdLimit) { !keysHeld() }
        ctx.expect(settled, "\(label): no keys of the case before are still held")
        if presses > 1 {
          await d.e2eOpenMiniWindow(tabID: otherID)
          try await ctx.waitUntil("another mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: otherID) != nil }
          if let other = d.e2eMiniWindow(tabID: otherID) { ctx.env.registerOwnWindow(other) }
          ctx.onCleanup { if d.e2eMiniWindow(tabID: otherID) != nil { app.effects.returnFromMiniWindow(otherTab) } }
        }
        try await otherAppInFront()
        let before = Set(app.effects.miniWindowTabs.map(\.id))
        let tabsBefore = Set(app.library.allTabs.map(\.id))
        delegate.showQuickSearch(personAsked: true)
        try await ctx.waitUntil("the bar has the keyboard", timeout: 3) {
          delegate.quickSearch.window?.isKeyWindow == true && delegate.quickSearch.window?.firstResponder is NSTextView
        }
        let panel = try ctx.unwrap(delegate.quickSearch.window, "panel")
        ctx.env.registerOwnWindow(panel)
        await E2EInput.type(typed, in: panel)
        await ctx.sleep(0.6)  // the bar's results for the typed text come in before ↩
        let trace = FrontTrace(ctx, label)
        if fast {
          for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = E2EInput.keyEvent(type, key: .returnKey, modifiers: [], in: panel) { E2EInput.dispatch(event, via: .post) }
          }
          if pause > 0 { await ctx.sleep(pause) }
          let addressed = toMain ? w : NSApp.keyWindow ?? panel
          ctx.log("\(label): D addressed to \(type(of: addressed))")
          for _ in 0..<presses { await LagInput.press(done, in: addressed) }
        } else {
          await E2EInput.press(.returnKey, in: panel)
        }
        // Typed fast, D may have marked it as done already: then it's among the closed pages.
        @MainActor func newPage() -> BrowserTab? {
          app.effects.miniWindowTabs.first { !before.contains($0.id) }
            ?? (fast ? (app.library.allTabs + app.actions.recentlyClosed).last { !tabsBefore.contains($0.id) } : nil)
        }
        try await ctx.waitUntil("\(label): it opens in a mini-window", timeout: 5) { newPage() != nil }
        if fast {
          // A search's page loads from the web, slower on some Macs: its D waits for it as long as Dew holds it, then
          // acts. Wait for that, not a fixed time.
          let delivered = await ctx.poll(timeout: holdLimit) { !keysHeld() }
          ctx.log("\(label): held keys sent on \(delivered)")
          _ = await ctx.poll(timeout: 1) {
            newPage().map { isDone($0) || d.e2eMiniWindow(tabID: $0.id.uuidString) == nil } == true || isDone(mainTab) || isDone(otherTab)
          }
          // Room for a key that went to the wrong window to show there (D twice: the second D).
          _ = await ctx.poll(timeout: 0.6) { isDone(mainTab) || isDone(otherTab) }
        }
        let pickedTab = newPage()
        let picked = try ctx.unwrap(pickedTab, "the picked page")
        ctx.onCleanup { if !isDone(picked), picked.id.uuidString != source["s"] { app.actions.removeTab(picked, canUndo: false) } }
        if !fast {
          let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: picked.id.uuidString), "its mini-window")
          ctx.env.registerOwnWindow(mini)
          // A person's pace: D a moment after the page shows, into whichever window has the keyboard.
          await ctx.sleep(pause)
          let key = NSApp.keyWindow
          ctx.expect(mini.isKeyWindow, "\(label): the mini-window has the keyboard")
          // Its page, as a click on it would give it.
          let page = try ctx.unwrap(d.e2eBrowser(tabID: picked.id.uuidString), "its page")
          let pageFocused = await ctx.poll(timeout: 2) { (mini.firstResponder as? NSView)?.isDescendant(of: page.view) == true }
          ctx.expect(pageFocused, "\(label): its page has the keyboard", mini.firstResponder.map { "\(type(of: $0))" } ?? "none")
          if let key { await LagInput.press(done, in: key) }
          _ = await ctx.poll(timeout: 0.6) {
            isDone(picked) || d.e2eMiniWindow(tabID: picked.id.uuidString) == nil || isDone(mainTab) || isDone(otherTab)
          }
        }
        trace.finish()
        ctx.log("\(label): main page done \(isDone(mainTab)), picked page done \(isDone(picked)), its mini-window open \(d.e2eMiniWindow(tabID: picked.id.uuidString) != nil), key \(NSApp.keyWindow.map { "\(type(of: $0))" } ?? "none")")
        ctx.expect(!isDone(mainTab), "\(label): the main window's page isn't marked as done")
        ctx.expect(!isDone(otherTab), "\(label): the other mini-window's page isn't marked as done")
        ctx.expect(isDone(picked) || d.e2eMiniWindow(tabID: picked.id.uuidString) == nil, "\(label): the picked page is marked as done")
        if isDone(mainTab) { return }
      }

      // Its address edited right behind ↩ (⌥Space): the page arriving in the mini-window doesn't take the field's
      // keyboard (it was asked to take it as the mini-window opened).
      let edit = try ctx.unwrap(system.env.shortcuts.shortcuts(for: .editMainPageLink).first, "edit address's keys")
      try await otherAppInFront()
      let before = Set(app.effects.miniWindowTabs.map(\.id))
      delegate.showQuickSearch(personAsked: true)
      try await ctx.waitUntil("the bar has the keyboard", timeout: 3) {
        delegate.quickSearch.window?.isKeyWindow == true && delegate.quickSearch.window?.firstResponder is NSTextView
      }
      let panel = try ctx.unwrap(delegate.quickSearch.window, "panel")
      await E2EInput.type(try fixtureAddress(), in: panel)
      await ctx.sleep(0.6)  // the bar's results for the typed address come in before ↩
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        if let event = E2EInput.keyEvent(type, key: .returnKey, modifiers: [], in: panel) { E2EInput.dispatch(event, via: .post) }
      }
      await LagInput.press(edit, in: panel)
      try await ctx.waitUntil("it opens in a mini-window", timeout: 5) { app.effects.miniWindowTabs.contains { !before.contains($0.id) } }
      let edited = try ctx.unwrap(app.effects.miniWindowTabs.first { !before.contains($0.id) }, "the picked page")
      ctx.onCleanup { if !isDone(edited) { app.actions.removeTab(edited, canUndo: false) } }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: edited.id.uuidString), "its mini-window")
      ctx.env.registerOwnWindow(mini)
      try await ctx.waitUntil("its address is edited there", timeout: 3) {
        system.env.modals.modal?.isLazySearch == true && system.env.modals.showingInMiniWindowTabID == edited.id
      }
      try await ctx.waitUntil("the page shows in the mini-window", timeout: 10) {
        d.e2eBrowser(tabID: edited.id.uuidString).map { $0.view.window === mini && !$0.state.isLoading } == true
      }
      // With another app in front, the keyboard passes through the window and the page as the page shows, then
      // comes back to the field: the check reads where it ends up, a second on.
      await ctx.sleep(1)
      ctx.expect(mini.firstResponder is NSTextView, "the address field keeps the keyboard once the page shows",
                 mini.firstResponder.map { "\(type(of: $0))" } ?? "none")
    }

    s.test("mini-window: the pointing hand over the title pill and the header's buttons, in a mini-window and the main window",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      // The hardware pointer only moves in a foreground run with Dew active (`E2EInput.hover`); a probe, not proof
      // of what's drawn: the look is checked by hand.
      if E2EBackground.enabled { try ctx.skip("the pointer can't be read in a background run") }
      let (d, w) = try await ctx.shell()
      // Its own page in the main window, for the main window's pill (the one an earlier test showed is gone with its
      // workspace).
      let ids = try await ctx.workspace(d, "Hand", tree: [("t", [])], urls: [try ctx.fixture("/theme/red.html")])
      try await ctx.clickRow(d, w, try ctx.unwrap(ids["t"], "tab"))
      try await ctx.waitUntil("the main title pill shows", timeout: 3) { E2EViewFrames.frame("topbar.titleBar", in: w) != nil }
      let (app, tab, mini) = try await ctx.externalMiniWindow(d, "/theme/blue.html")
      let id = tab.id.uuidString
      // The link's page loaded first: a navigation while it's still loading takes its place in history (no back), which
      // a mini-window opened right after other links from other apps hit every time.
      let first = try ctx.unwrap(d.e2eBrowser(tabID: id), "page browser")
      try await ctx.waitUntil("the link's page loaded", timeout: 10) {
        tab.liveState.loadState == .loaded(nil) && first.state.url?.path == "/theme/blue.html" && !first.state.isLoading
      }
      // A second page, so back shows.
      let next = try ctx.fixture("/theme/red.html", ["via": "pointer-\(UUID().uuidString.prefix(8))"])
      app.runtime.navigate(tab, to: next)
      try await ctx.waitUntil("back shows in the mini-window", timeout: 10) {
        app.runtime.canGoBack(tab) && E2EViewFrames.frame("miniWindow.back", in: mini) != nil
      }
      NSApp.activate()
      try await ctx.waitUntil("Dew is active", timeout: 3) { NSApp.isActive }
      @MainActor func isHand(_ cursor: NSCursor?) -> Bool {
        guard let cursor else { return false }
        return cursor === NSCursor.pointingHand || cursor.image.tiffRepresentation == NSCursor.pointingHand.image.tiffRepresentation
      }
      @MainActor func probe(_ control: String, in window: NSWindow, neutral: NSPoint) async throws {
        let frame = try ctx.unwrap(E2EViewFrames.frame(control, in: window), control)
        window.makeKeyAndOrderFront(nil)
        await E2EInput.hover(to: neutral, in: window)
        await ctx.sleep(0.2)  // the pointer rests off the control first
        await E2EInput.hover(to: NSPoint(x: frame.midX, y: frame.midY), in: window)
        _ = await ctx.poll(timeout: 0.3) { isHand(NSCursor.current) || isHand(NSCursor.currentSystem) }
        let current = NSCursor.current, system = NSCursor.currentSystem
        // What's under the pointer: the top window there and the view it hits (what would set the cursor).
        let point = NSPoint(x: frame.midX, y: frame.midY)
        let screenPoint = window.convertPoint(toScreen: point)
        let topNumber = NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0)
        let top = NSApp.windows.first { $0.windowNumber == topNumber }.map { "\(type(of: $0))" } ?? "other app #\(topNumber)"
        let hit = window.contentView?.superview?.hitTest(point).map { "\(type(of: $0))" } ?? "none"
        ctx.log("pointer over \(control): current hand \(isHand(current)), system hand \(isHand(system)); top window \(top)"
                + " (this one: \(topNumber == window.windowNumber)); hit \(hit); key \(window.isKeyWindow); tips \(NSApp.windows.filter { $0.isVisible && $0 is ToolTipWindow }.count)")
        // Another app's window over the spot (a notification on the test Mac): its cursor, not ours.
        guard topNumber == window.windowNumber else { return ctx.log("\(control) is covered by another app's window: not checked") }
        ctx.expect(isHand(current) || isHand(system), "the pointing hand over \(control)")
      }
      let header = try ctx.unwrap(E2EViewFrames.frame("miniWindow.done.\(id)", in: mini), "✓")
      let miniNeutral = NSPoint(x: (mini.contentView?.bounds.maxX ?? header.maxX + 12) - 6, y: header.midY)
      for control in ["miniWindow.titleBar.\(id)", "miniWindow.back", "miniWindow.done.\(id)", "miniWindow.openIn.\(id)", "miniWindow.openIn.list.\(id)"] {
        try await probe(control, in: mini, neutral: miniNeutral)
      }
      // The main window's pill and back, the same there.
      let pill = try ctx.unwrap(E2EViewFrames.frame("topbar.titleBar", in: w), "main title pill")
      let mainNeutral = NSPoint(x: pill.minX + 2, y: pill.minY - 6)
      try await probe("topbar.titleBar", in: w, neutral: mainNeutral)
      // Back shows whether or not the page can go back (steady), disabled with the arrow when it can't (design rule K2).
      let mainTab = try ctx.unwrap(UUID(uuidString: try ctx.unwrap(ids["t"], "tab")).flatMap { app.findTab($0) }, "main page")
      if E2EViewFrames.frame("topbar.back", in: w) != nil, app.runtime.canGoBack(mainTab) {
        try await probe("topbar.back", in: w, neutral: mainNeutral)
      } else {
        ctx.log("the main window's page can't go back: back not probed")
      }
    }

    s.test("mini-window: the close light keeps a link's page in its workspace without showing the main window",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let before = d.e2eActiveTabID()
      let (app, tab, mini) = try await ctx.externalMiniWindow(d, "/popup/links.html")
      let id = tab.id.uuidString
      let workspace = tab.workspace
      let light = try ctx.unwrap(E2EViewFrames.frame("miniWindow.trafficLights.close", in: mini), "close light")
      await E2EInput.hover(to: NSPoint(x: light.midX, y: light.midY), in: mini)
      await E2EInput.click(at: NSPoint(x: light.midX, y: light.midY), in: mini)
      try await ctx.waitUntil("the mini-window closes", timeout: 3) { d.e2eMiniWindow(tabID: id) == nil }
      _ = await ctx.poll(timeout: 0.4) { app.library.tab(withID: tab.id) == nil || tab.workspace !== workspace || d.e2eActiveTabID() != before }
      ctx.expect(app.library.tab(withID: tab.id) != nil && tab.workspace === workspace, "the page is kept in its workspace")
      ctx.expectEqual(d.e2eActiveTabID(), before, "the main window stays on its page")
      _ = w
    }
  }
}
