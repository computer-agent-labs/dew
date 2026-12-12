#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import ApplicationServices
import DewCore

/// Reported: a mini-window opened from another app on a second display brought the main window, on the other display,
/// in front of the app that was in front of it there. Only the mini-window comes forward: the main window keeps its
/// place in the window order, behind the other app's window, and never shows in front of it on the way (the window
/// server's order read every 1 ms off the main thread). ⌘-Tab and the Dock still bring every window forward, a click the window clicked. A Finder
/// window (a folder of the test's own) stands for the other app's; the order is the window server's
/// (`CGWindowListCopyWindowInfo`, front to back).
extension UISuites {
  func addMiniWindowOrderTests(_ s: E2ESuite) {
    s.test("mini-window: one opened from another app comes forward alone: the main window stays behind that app's window and never shows in front of it (a link through Launch Services, keys typed as it opens, a get URL event, a pick in ⌥⌘N's bar, a link on a second display); a link opening in the main window brings it forward at once, and with no link it comes within the wait; ⌘-Tab and the Dock bring every window forward, a click on one behind another app's brings that one alone, and a pick after ⌘-Tab leaves them there; with the main window minimized, a link's mini-window comes alone",
           timeout: 240, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      // It sizes a mini-window in code, which keeps that size for new ones: the size they took is put back.
      let keptSize = app.defaults.string(forKey: MiniWindowRegistry.sizeKey)
      ctx.onCleanup { app.defaults.set(keptSize, forKey: MiniWindowRegistry.sizeKey) }
      let finder = try ctx.unwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first, "Finder")
      let probe = try ctx.fixture("/theme/blue.html", ["via": "order-probe"])
      if OpenInWorkspaceUseCase.externalLinkPlan(for: probe, in: app.library).closePopOut {
        try ctx.skip("this profile opens links from other apps in the main window")
      }
      // Real keys, ⌘-Tab and a click on the Dock: posted to the window server; the Dock's item found by Accessibility.
      guard CGPreflightPostEventAccess() else { try ctx.envBlocked("no event-posting access: real keys, ⌘-Tab and a Dock click needed") }
      guard AXIsProcessTrusted() else { try ctx.envBlocked("no Accessibility access: Dew's Dock item is found through it") }
      // Finder's window: a folder only this test has. Deleting it closes the window.
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Dew order \(UUID().uuidString.prefix(8))")
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      ctx.onCleanup { try? FileManager.default.removeItem(at: folder) }
      let primary = try ctx.unwrap(NSScreen.screens.first, "primary display")
      let pointer = NSEvent.mouseLocation
      let previewMode = app.library.linkPreviewMode
      @MainActor func warp(to point: NSPoint) { CGWarpMouseCursorPosition(CGPoint(x: point.x, y: primary.frame.maxY - point.y)) }
      let sampler = WindowOrderSampler()
      ctx.onCleanup {
        _ = sampler.stop()
        ActivationStandIn.onShowForTests = nil
        app.library.linkPreviewMode = previewMode
        warp(to: pointer)
        delegate.quickSearch.hide()
        LinkSourceDisplay.windowsForTests = nil
        if w.isMiniaturized { w.deminiaturize(nil) }
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
      }
      let own = ProcessInfo.processInfo.processIdentifier
      let mainNumber = w.windowNumber

      /// Finder's frontmost window on screen, the main window and `mini`, front to back.
      @MainActor func named(_ windows: [(number: Int, pid: pid_t)], _ minis: [NSWindow] = []) -> [String] {
        windows.prefix(8).map { window in
          if window.number == mainNumber { return "main" }
          if minis.contains(where: { $0.windowNumber == window.number }) { return "mini" }
          if window.pid == finder.processIdentifier { return "Finder" }
          if window.pid == own { return "Dew#\(window.number)" }
          return "pid \(window.pid)"
        }
      }
      @MainActor func order(_ minis: NSWindow?...) -> (names: [String], finderAboveMain: Bool, miniFirst: Bool) {
        let names = named(WindowOrderSampler.showing(), minis.compactMap { $0 })
        let finderAt = names.firstIndex(of: "Finder")
        let mainAt = names.firstIndex(of: "main")
        return (names, finderAt != nil && mainAt != nil && finderAt! < mainAt!, names.first == "mini")
      }
      /// When Dew's window `number` was over Finder's window in `samples`: from, to (ms; nil: still at the end).
      func overFinder(_ samples: [WindowOrderSampler.Sample], _ number: Int) -> [(from: Double, to: Double?)] {
        var stretches: [(from: Double, to: Double?)] = []
        for sample in samples {
          let finderAt = sample.windows.firstIndex { $0.pid == finder.processIdentifier }
          let ownAt = sample.windows.firstIndex { $0.number == number }
          let over = finderAt != nil && ownAt != nil && ownAt! < finderAt!
          if over, stretches.last.map({ $0.to != nil }) ?? true { stretches.append((sample.ms, nil)) }
          if !over, let last = stretches.last, last.to == nil { stretches[stretches.count - 1].to = sample.ms }
        }
        return stretches
      }
      func describe(_ stretches: [(from: Double, to: Double?)]) -> String {
        stretches.map { String(format: "%.0f–%@ ms", $0.from, $0.to.map { String(format: "%.0f", $0) } ?? "end") }.joined(separator: ", ")
      }
      /// Every change the sampler saw, by name.
      @MainActor func log(_ label: String, _ samples: [WindowOrderSampler.Sample], _ minis: [NSWindow]) {
        for sample in samples { ctx.log(String(format: "order[%@] +%.1f ms %@", label, sample.ms, named(sample.windows, minis).joined(separator: " > "))) }
      }

      /// The main window key, then Finder in front with the folder's window, as when the user goes to another app.
      @MainActor func finderInFront(_ label: String) async throws {
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("Dew in front, the main window key (\(label))", timeout: 5) { NSApp.isActive && w.isKeyWindow }
        try UISuites.launchServicesOpen(["-a", "Finder", folder.path])
        try await ctx.waitUntil("Finder in front with its window over the main window (\(label))", timeout: 8) {
          !NSApp.isActive && NSWorkspace.shared.frontmostApplication == finder && order().finderAboveMain
        }
        await ctx.sleep(0.5)
        ctx.log("\(label) before: \(order().names.joined(separator: " > "))")
      }

      /// One way of opening `url` from Finder: its mini-window, in front with the keyboard, Dew active; Finder's window
      /// still over the main window, and never under it on the way.
      @MainActor func check(_ label: String, _ url: URL, screen: NSScreen? = nil, capture: Bool = false,
                            then: (NSWindow, UUID) async throws -> Void = { _, _ in }, open: () async throws -> Void) async throws {
        try await finderInFront(label)
        if capture, let screen = w.screen { ctx.captureScreen(screen, "\(label)-before") }
        sampler.start()
        try await open()
        try await ctx.waitUntil("\(label): its mini-window opens", timeout: 8) { app.effects.miniWindowTabs.contains { $0.url == url } }
        let tab = try ctx.unwrap(app.effects.miniWindowTabs.first { $0.url == url }, "\(label): its page")
        ctx.onCleanup { app.actions.removeTab(tab, canUndo: false) }
        let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tab.id.uuidString), "\(label): its mini-window")
        ctx.env.registerOwnWindow(mini)
        // Activation lands a moment after the mini-window shows, and whatever it raises with it.
        await ctx.sleep(1.5)
        let samples = sampler.stop()
        log(label, samples, [mini])
        let shown = overFinder(samples, mainNumber)
        ctx.expect(shown.isEmpty, "\(label): the main window never shows in front of Finder's window (1 ms sampling)", describe(shown))
        // No step: its foreground guard would make the main window key.
        let now = order(mini)
        ctx.expect(NSApp.isActive && mini.isKeyWindow, "\(label): Dew is active with the mini-window key",
                   "active \(NSApp.isActive), key \(NSApp.keyWindow.map { "\(type(of: $0))" } ?? "none")")
        ctx.expect(now.miniFirst, "\(label): the mini-window is in front of every window", now.names.joined(separator: " > "))
        ctx.expect(now.finderAboveMain, "\(label): Finder's window is still in front of the main window", now.names.joined(separator: " > "))
        ctx.expect(!ActivationStandIn.isUp, "\(label): the window standing in for the activation is gone")
        if let screen, let miniScreen = mini.screen {
          ctx.expect(MiniWindowRegistry.isOn(screen, miniScreen), "\(label): the mini-window is on the display it was asked on")
        }
        if capture, let screen = w.screen { ctx.captureScreen(screen, "\(label)-after") }
        try await then(mini, tab.id)
        app.actions.removeTab(tab, canUndo: false)
        try await ctx.waitUntil("\(label): its mini-window closes", timeout: 3) { d.e2eMiniWindow(tabID: tab.id.uuidString) == nil }
      }

      let dew = Bundle.main.bundleURL.path
      func key(_ code: CGKeyCode, _ down: Bool, _ flags: CGEventFlags = []) {
        let event = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: code, keyDown: down)
        event?.flags = flags
        event?.post(tap: .cghidEventTap)
      }

      // A link clicked in another app: Launch Services makes Dew active and sends it the link, as for a real click.
      LinkSourceDisplay.windowsForTests = []
      let viaOpen = try ctx.fixture("/theme/blue.html", ["via": "order-open-\(UUID().uuidString.prefix(8))"])
      try await check("link", viaOpen, capture: true) {
        try UISuites.launchServicesOpen(["-a", dew, viaOpen.absoluteString])
      }

      // Keys the person types as the link opens (X then Z), addressed to the main window as macOS addresses a key typed
      // that fast (posted while the stand-in is up: keys through the window server can arrive after the link): while the
      // window standing in for the activation has the keyboard they wait, then go to the mini-window, none to the main
      // window, none lost. Dew Agent's key meanwhile (an Escape it sends its own window, here the main window) goes there,
      // not held, not to the mini-window: straight to the window, so the app's key monitors don't see it.
      let seen = OrderTestLog()
      // Pointer action: none — the test watches which window keys reach
      let keyWatch = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        nonisolated(unsafe) let event = event
        MainActor.assumeIsolated {
          seen.keys.append((event.charactersIgnoringModifiers ?? "", NSApp.keyWindow?.windowNumber ?? 0, event.windowNumber))
        }
        return event
      }
      ctx.onCleanup { if let keyWatch { NSEvent.removeMonitor(keyWatch) } }
      let sentOnBefore = ActivationStandIn.keysSentOn
      let agentsBefore = ActivationStandIn.agentKeysPassedOn
      ActivationStandIn.onShowForTests = {
        ActivationStandIn.onShowForTests = nil
        for character: Character in ["x", "z"] {
          for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let persons = E2EInput.keyEvent(type, key: .character(character)!, modifiers: [], in: w) { WindowInput.dispatch(persons, via: .post) }
          }
        }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
          if let agents = E2EInput.keyEvent(type, key: .escape, modifiers: [], in: w) { WindowInput.asDew { WindowInput.dispatch(agents, via: .post) } }
        }
      }
      let typed = try ctx.fixture("/theme/blue.html", ["via": "order-keys-\(UUID().uuidString.prefix(8))"])
      try await check("keys", typed, then: { mini, _ in
        let theirs = seen.keys.filter { $0.key == "x" || $0.key == "z" }
        ctx.log("keys: \(theirs.map { "\($0.key)→\($0.window == mini.windowNumber ? "mini" : $0.window == mainNumber ? "main" : "#\($0.window)")" }); sent on by the stand-in: \(ActivationStandIn.keysSentOn - sentOnBefore)")
        ctx.expect(theirs.filter { $0.window == mini.windowNumber }.map(\.key) == ["x", "z"], "keys: X then Z reach the mini-window")
        ctx.expect(!theirs.contains { $0.window == mainNumber }, "keys: none reaches the main window")
        ctx.expect(ActivationStandIn.keysSentOn - sentOnBefore == 4, "keys: typed while the activation's stand-in had the keyboard, X and Z (down and up) were held and sent on, the agent's Escape not",
                   "\(ActivationStandIn.keysSentOn - sentOnBefore) sent on")
        let agents = seen.keys.filter { $0.key == "\u{1b}" }
        let passedOn = ActivationStandIn.agentKeysPassedOn - agentsBefore
        ctx.log("keys: the agent's Escape passed straight to the window it was sent: \(passedOn) events; seen by the key monitor addressed to \(agents.map { $0.addressed == mainNumber ? "main" : $0.addressed == mini.windowNumber ? "mini" : "#\($0.addressed)" })")
        ctx.expect(passedOn == 2, "keys: the agent's Escape (down and up), sent while the stand-in had the keyboard, went straight to the main window it was sent", "\(passedOn)")
        ctx.expect(!agents.contains { $0.window == mini.windowNumber || $0.addressed == mini.windowNumber }, "keys: the agent's Escape doesn't reach the mini-window")
      }) {
        try UISuites.launchServicesOpen(["-a", dew, typed.absoluteString])
      }
      ActivationStandIn.onShowForTests = nil

      // The link's Apple Event alone, with no activation from macOS first.
      let viaEvent = try ctx.fixture("/theme/blue.html", ["via": "order-event-\(UUID().uuidString.prefix(8))"])
      try await check("get URL", viaEvent) { try sendGetURL(viaEvent) }

      // A pick in ⌥⌘N's bar shown over Finder.
      let picked = try ctx.fixture("/theme/blue.html", ["via": "order-bar-\(UUID().uuidString.prefix(8))"])
      try await check("bar", picked) {
        delegate.showQuickSearch(personAsked: true)
        try await ctx.waitUntil("the bar has the keyboard", timeout: 3) {
          delegate.quickSearch.window?.isKeyWindow == true && delegate.quickSearch.window?.firstResponder is NSTextView
        }
        let panel = try ctx.unwrap(delegate.quickSearch.window, "panel")
        ctx.env.registerOwnWindow(panel)
        await E2EInput.type(picked.absoluteString, in: panel)
        await E2EInput.press(.returnKey, in: panel)
      }

      // Links set to open in the main window: it comes forward with the link, as soon as Dew has it.
      app.library.linkPreviewMode = .never
      try await finderInFront("main window")
      let inMain = try ctx.fixture("/theme/blue.html", ["via": "order-main-\(UUID().uuidString.prefix(8))"])
      sampler.start()
      try UISuites.launchServicesOpen(["-a", dew, inMain.absoluteString])
      try await ctx.waitUntil("main window: the link opens there, the main window key", timeout: 8) {
        app.focusedTab?.url == inMain && NSApp.isActive && w.isKeyWindow
      }
      await ctx.sleep(1)
      let inMainSamples = sampler.stop()
      log("main window", inMainSamples, [])
      let cameAt = overFinder(inMainSamples, mainNumber).first?.from
      ctx.log(String(format: "main window: in front of Finder's window %@ after the link was opened", cameAt.map { String(format: "%.0f ms", $0) } ?? "never"))
      ctx.expect(cameAt.map { $0 < ActivationStandIn.linkWait * 1000 } ?? false, "main window: it comes in front of Finder's window within \(ActivationStandIn.linkWait) s",
                 cameAt.map { String(format: "%.0f ms", $0) } ?? "never")
      ctx.expect(!order().finderAboveMain, "main window: it stays in front of Finder's window", order().names.joined(separator: " > "))
      app.library.linkPreviewMode = previewMode
      if let tab = app.library.allTabs.first(where: { $0.url == inMain }) { app.actions.removeTab(tab, canUndo: false) }

      // macOS made Dew active for something to open, and nothing came: the main window comes forward within the wait.
      // The stand-in shows nothing meanwhile: not in the Window menu or to accessibility, no title, 1×1 and clear.
      NSApp.activate()
      w.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("no link: Dew in front, the main window key", timeout: 5) { NSApp.isActive && w.isKeyWindow }
      let shownAt = ProcessInfo.processInfo.systemUptime
      ActivationStandIn.show(holding: try ctx.unwrap(w as? MainWindow, "no link: the main window"), forLink: true)
      let standIn = try ctx.unwrap(ActivationStandIn.windowForTests, "no link: the stand-in")
      ctx.expect(standIn.isKeyWindow && !w.isKeyWindow, "no link: the stand-in has the keyboard")
      ctx.expect(!(NSApp.windowsMenu?.items.contains { ($0.target as AnyObject?) === standIn } ?? false), "no link: the stand-in isn't in the Window menu")
      let accessible = (NSApp.accessibilityChildren() ?? []) + (NSApp.accessibilityWindows() ?? [])
      ctx.expect(!accessible.contains { ($0 as AnyObject) === standIn }, "no link: the stand-in isn't shown to accessibility")
      ctx.expect(standIn.title.isEmpty && standIn.frame.size == NSSize(width: 1, height: 1) && !standIn.isOpaque && standIn.backgroundColor == .clear,
                 "no link: the stand-in has no title, is 1×1 and clear", "\(standIn.title) \(standIn.frame.size)")
      try await ctx.waitUntil("no link: the main window has the keyboard again", timeout: ActivationStandIn.linkWait + 1) { w.isKeyWindow && !ActivationStandIn.isUp }
      let waited = ProcessInfo.processInfo.systemUptime - shownAt
      ctx.log(String(format: "no link: the main window back after %.0f ms", waited * 1000))
      ctx.expect(waited < ActivationStandIn.linkWait + 0.2, "no link: the main window is back within \(ActivationStandIn.linkWait) s", String(format: "%.2f s", waited))
      ctx.expect(!standIn.isVisible && w.isMainWindow, "no link: the stand-in is gone, the main window main again")

      // ⌘-Tab and a click on Dew's Dock item: every window comes forward and stays (nothing put back), the stand-in never
      // up. A mini-window left open stands for Dew's other windows.
      let kept = try ctx.fixture("/theme/blue.html", ["via": "order-kept-\(UUID().uuidString.prefix(8))"])
      try await finderInFront("kept")
      try UISuites.launchServicesOpen(["-a", dew, kept.absoluteString])
      try await ctx.waitUntil("kept: its mini-window opens", timeout: 8) { app.effects.miniWindowTabs.contains { $0.url == kept } }
      let keptTab = try ctx.unwrap(app.effects.miniWindowTabs.first { $0.url == kept }, "kept: its page")
      ctx.onCleanup { app.actions.removeTab(keptTab, canUndo: false) }
      let keptMini = try ctx.unwrap(d.e2eMiniWindow(tabID: keptTab.id.uuidString), "kept: its mini-window")
      ctx.env.registerOwnWindow(keptMini)
      @MainActor func everyWindowForward(_ label: String, _ act: () async -> Void) async throws {
        try await finderInFront(label)
        let before = order(keptMini)
        ctx.expect(before.names.firstIndex(of: "Finder").map { f in before.names.firstIndex(of: "mini").map { f < $0 } ?? false } ?? false,
                   "\(label): Finder's window is in front of the mini-window too", before.names.joined(separator: " > "))
        seen.standIns = 0
        ActivationStandIn.onShowForTests = { seen.standIns += 1 }
        sampler.start()
        await act()
        try await ctx.waitUntil("\(label): Dew is active", timeout: 5) { NSApp.isActive }
        await ctx.sleep(1)
        log(label, sampler.stop(), [keptMini])
        ActivationStandIn.onShowForTests = nil
        let now = order(keptMini)
        let finderAt = now.names.firstIndex(of: "Finder") ?? .max
        ctx.expect((now.names.firstIndex(of: "main") ?? .max) < finderAt && (now.names.firstIndex(of: "mini") ?? .max) < finderAt,
                   "\(label): the main window and the mini-window both come in front of Finder's window, and stay", now.names.joined(separator: " > "))
        ctx.expect(seen.standIns == 0, "\(label): no stand-in: nothing held back")
      }
      @MainActor func commandTab() async {
        key(0x37, true, .maskCommand)
        await ctx.sleep(0.08)
        key(0x30, true, .maskCommand)
        await ctx.sleep(0.05)
        key(0x30, false, .maskCommand)
        await ctx.sleep(0.15)
        key(0x37, false)
      }
      try await everyWindowForward("⌘-Tab") { await commandTab() }
      /// A real click at `point` (global, top-left).
      @MainActor func click(at point: CGPoint) async {
        let source = CGEventSource(stateID: .hidSystemState)
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        await ctx.sleep(0.3)
        CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        await ctx.sleep(0.08)
        CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
      }
      let item = try ctx.unwrap(dockItem(), "Dew's item in the Dock")
      try await everyWindowForward("Dock") { await click(at: item) }

      // A click on a Dew window behind Finder's: that window comes forward with the click, alone (as macOS does for any
      // app). Not a link's activation: no stand-in, nothing kept to put back. The mini-window is not the window AppKit
      // last had key, the main window is.
      for (label, clicked, other) in [("click on the main window", w as NSWindow, keptMini), ("click on a mini-window", keptMini, w as NSWindow)] {
        try await finderInFront(label)
        if clicked !== w, let screen = w.screen {
          // The main window can fill its display: the mini-window, smaller, goes in front of it (Dew not active: Finder's
          // window stays in front of both, the main window still the one Dew last had key), clear of Finder's window.
          let finderRect = finderWindowRect().map { NSRect(x: $0.minX, y: primary.frame.maxY - $0.maxY, width: $0.width, height: $0.height) } ?? .zero
          let area = screen.visibleFrame, size = NSSize(width: 360, height: 360)
          let spots = stride(from: area.minY, through: area.maxY - size.height, by: 40).flatMap { y in
            stride(from: area.minX, through: area.maxX - size.width, by: 40).map { NSPoint(x: $0, y: y) }
          }
          ctx.log("\(label): Finder's window \(finderRect), display \(area)")
          let spot = try ctx.unwrap(spots.first { !NSRect(origin: $0, size: size).insetBy(dx: -8, dy: -8).intersects(finderRect) },
                                    "\(label): room beside Finder's window")
          clicked.setFrame(NSRect(origin: spot, size: size), display: true)
          clicked.order(.above, relativeTo: w.windowNumber)
          await ctx.sleep(0.3)
          ctx.log("\(label) moved: \(order(keptMini).names.joined(separator: " > ")); main still key \(w.isKeyWindow)")
        }
        let visible = visiblePoint(of: clicked.windowNumber)
        if visible.point == nil { ctx.log("\(label): nowhere to click: \(visible.covers)") }
        let point = try ctx.unwrap(visible.point, "\(label): a point where it shows")
        seen.standIns = 0
        seen.activations = []
        seen.clicks = []
        ActivationStandIn.onShowForTests = { seen.standIns += 1 }
        // After `OrderBehindOtherApps`' own observer (registered at launch): what it kept for this activation.
        let activation = NotificationCenter.default.addObserver(forName: NSApplication.willBecomeActiveNotification, object: nil, queue: .main) { _ in
          MainActor.assumeIsolated {
            let event = NSApp.currentEvent
            let bits = event.map { $0.type == .appKitDefined && $0.subtype == .applicationActivated ? $0.data2 : -1 } ?? -2
            seen.activations.append((bits, DewActivation.of(event), OrderBehindOtherApps.beforeActivation(within: 5) != nil, ActivationStandIn.isUp))
            seen.notes.append(String(format: "+%.1f ms willBecomeActive, current event type %@ (%.1f ms old)", (ProcessInfo.processInfo.systemUptime - seen.t0) * 1000,
                                     event.map { "\($0.type.rawValue)" } ?? "none", event.map { (ProcessInfo.processInfo.systemUptime - $0.timestamp) * 1000 } ?? 0))
          }
        }
        // Pointer action: none — the test watches which window the click reaches
        let clickWatch = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
          let number = event.windowNumber
          MainActor.assumeIsolated { seen.clicks.append(number) }
          return event
        }
        let changes = [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification].map { name in
          NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { seen.notes.append(String(format: "+%.1f ms %@", (ProcessInfo.processInfo.systemUptime - seen.t0) * 1000, name.rawValue)) }
          }
        }
        seen.notes = []
        seen.t0 = ProcessInfo.processInfo.systemUptime
        sampler.start()
        await click(at: point)
        try await ctx.waitUntil("\(label): Dew is active", timeout: 5) { NSApp.isActive }
        await ctx.sleep(1)
        let samples = sampler.stop()
        NotificationCenter.default.removeObserver(activation)
        changes.forEach { NotificationCenter.default.removeObserver($0) }
        ctx.log("\(label): \(seen.notes.joined(separator: "; ")) (mouse-down posted at +300 ms)")
        if let clickWatch { NSEvent.removeMonitor(clickWatch) }
        ActivationStandIn.onShowForTests = nil
        log(label, samples, [keptMini])
        let activations = seen.activations.map { "data2 0x\(String($0.bits, radix: 16)) \($0.kind), kept \($0.kept), stand-in \($0.standIn)" }
        ctx.log("\(label): activations \(activations); mouse-downs in \(seen.clicks.map { $0 == mainNumber ? "main" : $0 == keptMini.windowNumber ? "mini" : "#\($0)" })")
        // AppKit activates Dew inside the mouse-down (read as the person's own input), then the activation event comes.
        ctx.expect(!seen.activations.isEmpty && seen.activations.allSatisfy { $0.kind == .plain || $0.kind == .allWindows }
                     && seen.activations.filter { $0.bits >= 0 }.allSatisfy { [0x40, 0x50].contains($0.bits) },
                   "\(label): not a link's activation (the mouse-down's own, data2 0x40 or 0x50)", activations.joined(separator: "; "))
        ctx.expect(seen.activations.allSatisfy { !$0.kept && !$0.standIn } && seen.standIns == 0,
                   "\(label): no stand-in, no order kept to put back at any point", "stand-ins \(seen.standIns), \(activations)")
        ctx.expect(seen.clicks == [clicked.windowNumber], "\(label): the click reaches it once, as a mouse-down", "\(seen.clicks)")
        let raised = overFinder(samples, other.windowNumber)
        ctx.expect(raised.isEmpty, "\(label): the other window never shows in front of Finder's window (1 ms sampling)", describe(raised))
        let now = named(WindowOrderSampler.showing(), [keptMini])
        let finderAt = now.firstIndex(of: "Finder") ?? .max
        let name = clicked === w ? "main" : "mini"
        ctx.expect(NSApp.isActive && clicked.isKeyWindow && (now.firstIndex(of: name) ?? .max) < finderAt,
                   "\(label): it comes in front of Finder's window with the keyboard, and stays", now.joined(separator: " > "))
        ctx.expect((now.firstIndex(of: name == "main" ? "mini" : "main") ?? .max) > finderAt,
                   "\(label): the other window stays behind Finder's window", now.joined(separator: " > "))
      }

      // A link with the main window minimized: no main window to hold; the stand-in takes the place of the window AppKit
      // would re-show (an older mini-window, the last one used; with none, nothing comes up). Only the link's mini-window
      // comes in front of Finder's window, and the main window stays minimized.
      @MainActor func minimizedLink(_ label: String, older: NSWindow?) async throws {
        NSApp.activate()
        if !w.isMiniaturized { w.miniaturize(nil) }
        try await ctx.waitUntil("\(label): the main window minimized", timeout: 5) { w.isMiniaturized }
        older?.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("\(label): Dew in front", timeout: 5) { NSApp.isActive && older?.isKeyWindow != false }
        try UISuites.launchServicesOpen(["-a", "Finder", folder.path])
        try await ctx.waitUntil("Finder in front (\(label))", timeout: 8) { !NSApp.isActive && NSWorkspace.shared.frontmostApplication == finder }
        await ctx.sleep(0.5)
        ctx.log("\(label) before: \(order(older).names.joined(separator: " > "))")
        let url = try ctx.fixture("/theme/blue.html", ["via": "order-min-\(UUID().uuidString.prefix(8))"])
        seen.standIns = 0
        ActivationStandIn.onShowForTests = { seen.standIns += 1 }
        sampler.start()
        try UISuites.launchServicesOpen(["-a", dew, url.absoluteString])
        try await ctx.waitUntil("\(label): its mini-window opens", timeout: 8) { app.effects.miniWindowTabs.contains { $0.url == url } }
        let tab = try ctx.unwrap(app.effects.miniWindowTabs.first { $0.url == url }, "\(label): its page")
        ctx.onCleanup { app.actions.removeTab(tab, canUndo: false) }
        let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tab.id.uuidString), "\(label): its mini-window")
        ctx.env.registerOwnWindow(mini)
        await ctx.sleep(1.5)
        let samples = sampler.stop()
        ActivationStandIn.onShowForTests = nil
        log(label, samples, [mini])
        // Its own: the link's mini-window, its child windows, the stand-in (clear, 1×1).
        let its = Set([mini.windowNumber] + (mini.childWindows ?? []).map(\.windowNumber) + [ActivationStandIn.windowForTests?.windowNumber].compactMap { $0 })
        let others = Set(samples.flatMap { sample in
          sample.windows.prefix { $0.pid != finder.processIdentifier }.filter { $0.pid == own && !its.contains($0.number) }.map(\.number)
        })
        ctx.expect(others.isEmpty, "\(label): no Dew window but the link's mini-window comes in front of Finder's window (1 ms sampling)",
                   others.map { "#\($0) \(describe(overFinder(samples, $0)))" }.joined(separator: "; "))
        // With an older mini-window it stands in for it; with no window for AppKit to re-show, there's nothing to stand in for.
        ctx.expect(seen.standIns == (older == nil ? 0 : 1), older == nil ? "\(label): no stand-in (no window to re-show)" : "\(label): the stand-in comes up, with nothing held",
                   "\(seen.standIns)")
        ctx.expect(w.isMiniaturized, "\(label): the main window stays minimized")
        ctx.expect(NSApp.isActive && mini.isKeyWindow && order(mini).miniFirst, "\(label): the mini-window in front with the keyboard",
                   order(mini).names.joined(separator: " > "))
        ctx.expect(!ActivationStandIn.isUp, "\(label): the stand-in is gone")
        app.actions.removeTab(tab, canUndo: false)
        try await ctx.waitUntil("\(label): its mini-window closes", timeout: 3) { d.e2eMiniWindow(tabID: tab.id.uuidString) == nil }
      }
      try await minimizedLink("minimized, an older mini-window last used", older: keptMini)
      app.actions.removeTab(keptTab, canUndo: false)
      try await ctx.waitUntil("kept: its mini-window closes", timeout: 3) { d.e2eMiniWindow(tabID: keptTab.id.uuidString) == nil }
      try await minimizedLink("minimized, no mini-window", older: nil)
      w.deminiaturize(nil)
      try await ctx.waitUntil("the main window back from the Dock", timeout: 5) { !w.isMiniaturized }

      // The person brings Dew forward with ⌘-Tab, the main window in front of Finder's, then picks in ⌥⌘N's bar: what
      // they raised stays.
      try await finderInFront("raised")
      await commandTab()
      try await ctx.waitUntil("Dew in front, the main window over Finder's (raised)", timeout: 5) {
        NSApp.isActive && w.isKeyWindow && !order().finderAboveMain
      }
      let raisedPick = try ctx.fixture("/theme/blue.html", ["via": "r\(UUID().uuidString.prefix(4))"])
      delegate.showQuickSearch(personAsked: true)
      try await ctx.waitUntil("the bar has the keyboard (raised)", timeout: 3) {
        delegate.quickSearch.window?.isKeyWindow == true && delegate.quickSearch.window?.firstResponder is NSTextView
      }
      let raisedPanel = try ctx.unwrap(delegate.quickSearch.window, "panel (raised)")
      ctx.env.registerOwnWindow(raisedPanel)
      await E2EInput.type(raisedPick.absoluteString, in: raisedPanel, interval: 0.002)
      await E2EInput.press(.returnKey, in: raisedPanel)
      try await ctx.waitUntil("raised: its mini-window opens", timeout: 5) { app.effects.miniWindowTabs.contains { $0.url == raisedPick } }
      let raisedTab = try ctx.unwrap(app.effects.miniWindowTabs.first { $0.url == raisedPick }, "raised: its page")
      ctx.onCleanup { app.actions.removeTab(raisedTab, canUndo: false) }
      let raisedMini = try ctx.unwrap(d.e2eMiniWindow(tabID: raisedTab.id.uuidString), "raised: its mini-window")
      ctx.env.registerOwnWindow(raisedMini)
      await ctx.sleep(1)
      let raisedOrder = order(raisedMini)
      ctx.expect(raisedOrder.miniFirst && raisedMini.isKeyWindow, "raised: the mini-window is in front with the keyboard", raisedOrder.names.joined(separator: " > "))
      ctx.expect(!raisedOrder.finderAboveMain, "raised: the main window the person brought forward stays in front of Finder's window",
                 raisedOrder.names.joined(separator: " > "))
      app.actions.removeTab(raisedTab, canUndo: false)
      try await ctx.waitUntil("raised: its mini-window closes", timeout: 3) { d.e2eMiniWindow(tabID: raisedTab.id.uuidString) == nil }

      // The report: a link clicked on a second display, the main window and Finder's on the first.
      guard let display = E2EVirtualDisplay() else { try ctx.envBlocked("macOS made no virtual display (CGVirtualDisplay)") }
      ctx.onCleanup {
        display.remove()
        _ = await ctx.poll(timeout: 5) { display.screen == nil }
      }
      try await ctx.waitUntil("the second display is listed", timeout: 5) { display.screen != nil }
      let external = try ctx.unwrap(display.screen, "second display")
      let laptop = try ctx.unwrap(w.screen, "the main window's display")
      try ctx.require(!MiniWindowRegistry.isOn(external, laptop), "the main window is on another display")
      let second = try ctx.fixture("/theme/blue.html", ["via": "order-display-\(UUID().uuidString.prefix(8))"])
      try await check("second display", second, screen: external, capture: true) {
        warp(to: NSPoint(x: external.frame.midX, y: external.frame.midY))
        try await ctx.waitUntil("the pointer is on the second display", timeout: 3) { NSMouseInRect(NSEvent.mouseLocation, external.frame, false) }
        try UISuites.launchServicesOpen(["-a", dew, second.absoluteString])
      }
    }
    addMiniWindowOrderCaseTests(s)
  }
}

/// Dew's Dock item's centre, in global top-left coordinates, from the Dock's accessibility tree.
@MainActor private func dockItem() -> CGPoint? {
  guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
  let name = NSRunningApplication.current.localizedName ?? "Dew"
  func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
    return value
  }
  for list in value(AXUIElementCreateApplication(dock.processIdentifier), kAXChildrenAttribute) as? [AXUIElement] ?? [] {
    for item in value(list, kAXChildrenAttribute) as? [AXUIElement] ?? [] where value(item, kAXTitleAttribute) as? String == name {
      guard let position = value(item, kAXPositionAttribute), let size = value(item, kAXSizeAttribute),
            CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
      var origin = CGPoint.zero, extent = CGSize.zero
      AXValueGetValue(position as! AXValue, .cgPoint, &origin)
      AXValueGetValue(size as! AXValue, .cgSize, &extent)
      return CGPoint(x: origin.x + extent.width / 2, y: origin.y + extent.height / 2)
    }
  }
  return nil
}

/// A point (global, top-left) where window `number` shows in front of every other window, low in it (its page, not its
/// toolbar).
/// A point (global, top-left) where window `number` shows in front of every other window that takes clicks (overlays
/// above the menu bar's level, and the Dock's over a whole display, left out), low in it first (its page, not its toolbar). Nil, and what covers it.
@MainActor private func visiblePoint(of number: Int) -> (point: CGPoint?, covers: String) {
  let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
  let windows: [(number: Int, rect: CGRect, owner: String, layer: Int)] = list.compactMap { info in
    guard let window = info[kCGWindowNumber as String] as? Int, (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
          let layer = info[kCGWindowLayer as String] as? Int, layer <= Int(CGWindowLevelForKey(.mainMenuWindow)),
          let bounds = info[kCGWindowBounds as String], let rect = CGRect(dictionaryRepresentation: bounds as! CFDictionary) else { return nil }
    return (window, rect, info[kCGWindowOwnerName as String] as? String ?? "?", layer)
  }
  guard let rect = windows.first(where: { $0.number == number })?.rect else { return (nil, "not on screen") }
  // The Dock's window over a whole display on some Macs takes no clicks there (its items: the Dock case, by Accessibility).
  let clickable = windows.filter { $0.owner != "Dock" || !$0.rect.contains(rect) }
  for y in stride(from: 0.9, through: 0.1, by: -0.1) {
    for x in [0.5, 0.3, 0.7, 0.1, 0.9, 0.2, 0.8, 0.4, 0.6] {
      let point = CGPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * y)
      if clickable.first(where: { $0.rect.contains(point) })?.number == number { return (point, "") }
    }
  }
  let centre = CGPoint(x: rect.midX, y: rect.midY)
  return (nil, "it \(rect); at its centre: " + clickable.filter { $0.rect.contains(centre) }.prefix(4).map { "\($0.owner) layer \($0.layer) \($0.rect)" }.joined(separator: ", "))
}

/// Finder's front window's bounds (global, top-left).
@MainActor private func finderWindowRect() -> CGRect? {
  guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return nil }
  let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
  for info in list where info[kCGWindowOwnerPID as String] as? pid_t == finder.processIdentifier && (info[kCGWindowLayer as String] as? Int) == 0 {
    if let bounds = info[kCGWindowBounds as String], let rect = CGRect(dictionaryRepresentation: bounds as! CFDictionary) { return rect }
  }
  return nil
}

/// What the test saw: keys, by the window that had the keyboard; stand-ins shown.
@MainActor private final class OrderTestLog {
  /// The key, the key window as it was handled, and the window it was addressed to.
  var keys: [(key: String, window: Int, addressed: Int)] = []
  var standIns = 0
  /// Each activation: its event's `data2` (-1: not the activation event), what Dew read from it, whether an order was
  /// kept to put back, whether the stand-in was up.
  var activations: [(bits: Int, kind: DewActivation, kept: Bool, standIn: Bool)] = []
  /// The windows mouse-downs were for.
  var clicks: [Int] = []
  var notes: [String] = []
  var t0: TimeInterval = 0
}

/// The window server's order, read every 1 ms off the main thread: a window raised and put back within one main-thread
/// turn still shows. Keeps each change.
final class WindowOrderSampler: @unchecked Sendable {
  struct Sample: Sendable {
    let ms: Double
    let windows: [(number: Int, pid: pid_t)]
  }

  private let lock = NSLock()
  private var samples: [Sample] = []
  private var running = false
  private var generation = 0

  /// Windows on screen at the normal level, front to back.
  static func showing() -> [(number: Int, pid: pid_t)] {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.compactMap { info in
      guard (info[kCGWindowLayer as String] as? Int) == 0, let number = info[kCGWindowNumber as String] as? Int,
            let pid = info[kCGWindowOwnerPID as String] as? pid_t else { return nil }
      return (number, pid)
    }
  }

  func start() {
    let start = ProcessInfo.processInfo.systemUptime
    lock.lock()
    samples = []
    running = true
    generation += 1
    let mine = generation
    lock.unlock()
    let thread = Thread { [self] in
      var last: [Int] = []
      while true {
        lock.lock()
        let go = running && generation == mine
        lock.unlock()
        guard go else { return }
        let windows = Array(Self.showing().prefix(10))
        let numbers = windows.map(\.number)
        if numbers != last {
          last = numbers
          let sample = Sample(ms: (ProcessInfo.processInfo.systemUptime - start) * 1000, windows: windows)
          lock.lock()
          if generation == mine { samples.append(sample) }
          lock.unlock()
        }
        usleep(1000)
      }
    }
    thread.qualityOfService = .userInteractive
    thread.start()
  }

  func stop() -> [Sample] {
    lock.lock()
    defer { lock.unlock() }
    running = false
    return samples
  }
}
