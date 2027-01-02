#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

@MainActor private final class Transitions { var inFlight = 0; var events: [String] = []; var since: TimeInterval = 0 }

@MainActor private final class EnterTransitions { var inFlight = 0; var willEnter = 0; var didEnter = 0 }

@MainActor private final class Times { var entered = 0.0, exitBegan = 0.0, exitEnded = 0.0, browserKey: [Double] = [] }

@MainActor private final class Entry { var started = false; var ended = false }

@MainActor private final class Exit { var running = false }

@MainActor private final class Became { var browser = 0 }

@MainActor private final class MiniKey { var times: [Double] = [] }

/// Found: ⌃⌘F pressed again while the window was still leaving full screen left it windowed
/// with the app believing it was in full screen (`AppState.isFullScreen`): no stoplights of its own, the system's shown
/// instead, a solid frame, and the next launch opening in full screen. macOS announces the new entry
/// (`windowWillEnterFullScreen`) and then gives it up (`windowDidFailToEnterFullScreen`), which nothing handled.
extension UISuites {
  func addWindowFullScreenTests(_ s: E2ESuite) {
    s.test("window full screen: ⌃⌘F again while it leaves full screen, the app's full-screen state follows the window",
           requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let transitions = Transitions()
      let center = NotificationCenter.default
      var tokens: [NSObjectProtocol] = []
      for (name, delta, label) in [(NSWindow.willEnterFullScreenNotification, 1, "willEnter"), (NSWindow.didEnterFullScreenNotification, -1, "didEnter"),
                                   (NSWindow.willExitFullScreenNotification, 1, "willExit"), (NSWindow.didExitFullScreenNotification, -1, "didExit")] {
        tokens.append(center.addObserver(forName: name, object: w, queue: .main) { _ in
          MainActor.assumeIsolated {
            transitions.inFlight = max(0, transitions.inFlight + delta)
            transitions.events.append("\(label) \(Int((ProcessInfo.processInfo.systemUptime - transitions.since) * 1000))")
          }
        })
      }
      ctx.onCleanup {
        tokens.forEach(center.removeObserver)
        if w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
      }
      /// No transition left (a failed one announces no end: at most 6 s), then settle the window and give the app a moment to follow.
      @MainActor func settle() async {
        _ = await ctx.poll(timeout: 6) { transitions.inFlight == 0 }
        transitions.inFlight = 0
        await settleWindowLayers(ctx, in: w)
        _ = await ctx.poll(timeout: 1.5) {
          let fs = w.styleMask.contains(.fullScreen)
          let systemStoplights = w.standardWindowButton(.closeButton).map { !$0.isHidden } ?? false
          return app.isFullScreen == fs && systemStoplights == fs
        }
      }
      if w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil); await settle() }
      var mismatches: [String] = []
      for round in 1...5 {
        await E2EInput.press("f", modifiers: [.control, .command], in: w)
        try await ctx.waitUntil("round \(round): in full screen", timeout: 6) { w.styleMask.contains(.fullScreen) && transitions.inFlight == 0 }
        await settleWindowLayers(ctx, in: w)
        // Out, and again 250 ms into the animation.
        transitions.events = []
        transitions.since = ProcessInfo.processInfo.systemUptime
        await E2EInput.press("f", modifiers: [.control, .command], in: w)
        await ctx.sleep(0.25)  // mid-exit timing to press ⌃⌘F during the exit animation
        await E2EInput.press("f", modifiers: [.control, .command], in: w)
        await settle()
        let fs = w.styleMask.contains(.fullScreen)
        let systemStoplights = w.standardWindowButton(.closeButton).map { !$0.isHidden } ?? false
        // In what order a given-up entry's announcement comes against the exit's end: a close waits for the entry's end
        // only within its first seconds (`StaysClosedWindow.entryWait`), whichever it is.
        ctx.log("round \(round): window full screen \(fs), app \(app.isFullScreen), system stoplights shown \(systemStoplights); ms since out: \(transitions.events.joined(separator: ", "))")
        if app.isFullScreen != fs || systemStoplights != fs {
          mismatches.append("round \(round): window \(fs), app \(app.isFullScreen), system stoplights \(systemStoplights)")
        }
        if fs { await E2EInput.press("f", modifiers: [.control, .command], in: w); await settle() }
      }
      ctx.expect(mismatches.isEmpty, "the app's full-screen state and the stoplights match the window after each round",
                 mismatches.joined(separator: "; "))
    }

    // The same for a mini-window: its controller announced the entry's look
    // (`windowWillEnterFullScreen`) and nothing put it back when macOS gave the entry up. On macOS 27, macOS
    // gives no mini-window entry up here: ⌃⌘F pressed again during its exit announces none. The rounds in which it did
    // are counted (metric "entries given up"); with none, only the look following the window is checked, and the log
    // says the given-up path wasn't exercised.
    s.test("window full screen: a mini-window's ⌃⌘F again while it leaves full screen, its look follows the window (counts entries macOS gives up)",
           timeout: 150, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Mini full screen", tree: [("m", [])], urls: [try ctx.fixture("/tab", ["n": "71"])])
      let id = t["m"]
      let tabID = try ctx.unwrap(UUID(uuidString: id), "page id")
      try await ctx.clickRow(d, w, id)
      let b = try await ctx.readyBrowser(d, w, id)
      await d.e2eOpenMiniWindow(tabID: id)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: id) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: id), "mini-window")
      let controller = try ctx.unwrap(mini.windowController as? MiniWindowController, "its controller")
      try await ctx.waitUntil("page shown in the mini-window", timeout: 3) { b.view.window === mini }
      let transitions = EnterTransitions()
      let center = NotificationCenter.default
      var tokens: [NSObjectProtocol] = []
      for (name, delta) in [(NSWindow.willEnterFullScreenNotification, 1), (NSWindow.didEnterFullScreenNotification, -1),
                            (NSWindow.willExitFullScreenNotification, 1), (NSWindow.didExitFullScreenNotification, -1)] {
        tokens.append(center.addObserver(forName: name, object: mini, queue: .main) { _ in
          MainActor.assumeIsolated {
            transitions.inFlight = max(0, transitions.inFlight + delta)
            if name == NSWindow.willEnterFullScreenNotification { transitions.willEnter += 1 }
            if name == NSWindow.didEnterFullScreenNotification { transitions.didEnter += 1 }
          }
        })
      }
      ctx.onCleanup {
        tokens.forEach(center.removeObserver)
        if mini.styleMask.contains(.fullScreen) {
          mini.toggleFullScreen(nil)
          _ = await ctx.poll(timeout: 6) { !mini.styleMask.contains(.fullScreen) }
          await settleWindowLayers(ctx, in: mini)
        }
        if w.styleMask.contains(.fullScreen) {
          w.toggleFullScreen(nil)
          _ = await ctx.poll(timeout: 6) { !w.styleMask.contains(.fullScreen) }
          await settleWindowLayers(ctx, in: w)
        }
        app.effects.miniWindows.close(tabID: tabID)
      }
      @MainActor func settle() async {
        _ = await ctx.poll(timeout: 6) { transitions.inFlight == 0 }
        transitions.inFlight = 0
        await settleWindowLayers(ctx, in: mini)
        _ = await ctx.poll(timeout: 1.5) {
          let fs = mini.styleMask.contains(.fullScreen)
          let systemStoplights = mini.standardWindowButton(.closeButton).map { !$0.isHidden } ?? false
          return controller.state.isFullScreen == fs && systemStoplights == fs
        }
      }
      @MainActor func press() async { await E2EInput.press("f", modifiers: [.control, .command], in: mini) }
      try await ctx.env.ensureForeground(mini)
      var mismatches: [String] = []
      var givenUpRounds = 0, rounds = 0
      // How far into the exit animation the third press comes: a range of moments (the browser window's test: 250 ms). A
      // mini-window's exit is shorter: by 500 ms it is over and the browser window is the key window (it takes ⌃⌘F then).
      for (round, delay) in zip(1..., [0.1, 0.2, 0.25, 0.3, 0.4]) {
        if !mini.isKeyWindow {
          mini.makeKeyAndOrderFront(nil)
          _ = await ctx.poll(timeout: 2) { mini.isKeyWindow }
        }
        await press()
        let entered = await ctx.poll(timeout: 6) { mini.styleMask.contains(.fullScreen) && transitions.inFlight == 0 }
        if !entered {
          ctx.expect(false, "round \(round): ⌃⌘F in the mini-window puts it in full screen",
                     "mini-window \(mini.styleMask.contains(.fullScreen)), browser window \(w.styleMask.contains(.fullScreen)), key \(NSApp.keyWindow === mini ? "mini" : NSApp.keyWindow === w ? "browser" : "other")")
          break
        }
        await settleWindowLayers(ctx, in: mini)
        // Out, and again `delay` into the animation.
        let (willBefore, didBefore) = (transitions.willEnter, transitions.didEnter)
        await press()
        await ctx.sleep(delay)  // mid-exit timing sweep to press ⌃⌘F during the exit animation
        let key = NSApp.keyWindow === mini ? "mini" : NSApp.keyWindow === w ? "browser" : NSApp.keyWindow == nil ? "none" : "other"
        await press()
        await settle()
        let given = (transitions.willEnter - willBefore) - (transitions.didEnter - didBefore)
        rounds += 1
        if given > 0 { givenUpRounds += 1 }
        let fs = mini.styleMask.contains(.fullScreen)
        let systemStoplights = mini.standardWindowButton(.closeButton).map { !$0.isHidden } ?? false
        ctx.log("round \(round), again \(Int(delay * 1000)) ms in (key: \(key)): entries announced \(transitions.willEnter - willBefore), given up \(given); mini-window full screen \(fs), its look \(controller.state.isFullScreen), system stoplights shown \(systemStoplights)")
        if controller.state.isFullScreen != fs || systemStoplights != fs {
          mismatches.append("round \(round): window \(fs), look \(controller.state.isFullScreen), system stoplights \(systemStoplights)")
        }
        if fs { await press(); await settle() }
      }
      ctx.metric("entries given up", Double(givenUpRounds), unit: "rounds")
      if givenUpRounds == 0 {
        ctx.log("macOS gave up no entry in \(rounds) rounds: the given-up path (windowDidFailToEnterFullScreen) wasn't exercised; only the look following the window was checked")
      } else {
        ctx.log("macOS gave up an entry in \(givenUpRounds) of \(rounds) rounds")
      }
      ctx.expect(!w.styleMask.contains(.fullScreen), "the browser window stays out of full screen")
      ctx.expect(mismatches.isEmpty, "the mini-window's full-screen look and the stoplights match the window after each round",
                 mismatches.joined(separator: "; "))
    }
  
    // Out of full screen, macOS hands the keyboard to the browser window about half a second later, so ⌃⌘F pressed to
    // go back in would put the browser window in full screen. The mini-window keeps the keyboard:
    // in, out, a second's wait, ⌃⌘F again (nothing made it key in between) puts the mini-window back in.
    s.test("window full screen: a mini-window out of full screen keeps the keyboard; ⌃⌘F a second later puts it back in",
           timeout: 120, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Mini keeps keys", tree: [("m", [])], urls: [try ctx.fixture("/tab", ["n": "72"])])
      let id = t["m"]
      let tabID = try ctx.unwrap(UUID(uuidString: id), "page id")
      try await ctx.clickRow(d, w, id)
      let b = try await ctx.readyBrowser(d, w, id)
      await d.e2eOpenMiniWindow(tabID: id)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: id) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: id), "mini-window")
      try await ctx.waitUntil("page shown in the mini-window", timeout: 3) { b.view.window === mini }
      ctx.onCleanup {
        for window in [mini, w] where window.styleMask.contains(.fullScreen) {
          window.toggleFullScreen(nil)
          _ = await ctx.poll(timeout: 6) { !window.styleMask.contains(.fullScreen) }
          await settleWindowLayers(ctx, in: window)
        }
        app.effects.miniWindows.close(tabID: tabID)
      }
      @MainActor func key() -> String { NSApp.keyWindow === mini ? "mini" : NSApp.keyWindow === w ? "browser" : NSApp.keyWindow == nil ? "none" : "other" }
      @MainActor func press() async { await E2EInput.press("f", modifiers: [.control, .command], in: NSApp.keyWindow ?? mini) }
      // When macOS hands the keyboard to the browser window, against the exit's start and end (logged: the keeper's
      // window for taking it back, 1.5 s from the end, is meant to cover it).
      let times = Times()
      let center = NotificationCenter.default
      let timeTokens = [
        center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: mini, queue: .main) { _ in
          MainActor.assumeIsolated { times.entered = ProcessInfo.processInfo.systemUptime } },
        center.addObserver(forName: NSWindow.willExitFullScreenNotification, object: mini, queue: .main) { _ in
          MainActor.assumeIsolated { times.exitBegan = ProcessInfo.processInfo.systemUptime; times.browserKey = [] } },
        center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: mini, queue: .main) { _ in
          MainActor.assumeIsolated { times.exitEnded = ProcessInfo.processInfo.systemUptime } },
        center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: w, queue: .main) { _ in
          MainActor.assumeIsolated { times.browserKey.append(ProcessInfo.processInfo.systemUptime) } },
      ]
      ctx.onCleanup { timeTokens.forEach(center.removeObserver) }
      try await ctx.env.ensureForeground(mini)
      var failures: [String] = []
      // Round 1 starts from the key mini-window; later rounds start from wherever the keyboard went after the last exit.
      // AppKit ignores ⌃⌘F during the animation, whose length swings with load (642–2914 ms in a VM on a busy Mac), so
      // each press waits for the end of the last one's animation, not a fixed time.
      for round in 1...3 {
        let pressedIn = ProcessInfo.processInfo.systemUptime
        await press()
        guard await ctx.poll(timeout: 8, { times.entered >= pressedIn }) else {
          failures.append("round \(round): ⌃⌘F (key: \(key())) didn't put the mini-window in full screen; browser window full screen \(w.styleMask.contains(.fullScreen))")
          break
        }
        let pressedOut = ProcessInfo.processInfo.systemUptime
        await press()
        guard await ctx.poll(timeout: 8, { times.exitEnded >= pressedOut }) else {
          failures.append("round \(round): ⌃⌘F (key: \(key())) didn't take the mini-window out of full screen")
          break
        }
        await ctx.sleep(1)  // wait past macOS's ~0.5 s post-exit key-window handoff
        let handoffs = times.browserKey.map { String(format: "%.0f ms", ($0 - times.exitBegan) * 1000) }
        ctx.log("round \(round): out of full screen, a second later the key window is \(key()); the exit took "
                + String(format: "%.0f ms", (times.exitEnded - times.exitBegan) * 1000) + ", macOS handed the keyboard to the browser window "
                + (handoffs.isEmpty ? "not at all" : handoffs.joined(separator: ", ") + " after it began"))
        if NSApp.keyWindow !== mini { failures.append("round \(round): a second out of full screen, the key window is \(key())") }
      }
      // And once more from there: ⌃⌘F puts the mini-window back in.
      await press()
      let backIn = await ctx.poll(timeout: 8) { mini.styleMask.contains(.fullScreen) }
      if !backIn { failures.append("⌃⌘F after the last exit (key: \(key())): mini-window \(mini.styleMask.contains(.fullScreen)), browser window \(w.styleMask.contains(.fullScreen))") }
      ctx.expect(!w.styleMask.contains(.fullScreen), "the browser window stays out of full screen")
      ctx.expect(failures.isEmpty, "out of full screen the mini-window keeps the keyboard, and ⌃⌘F puts it back in", failures.joined(separator: "; "))
    }
  
    // Found: the size new mini-windows take was the screen's while one was in full screen, and
    // stayed so when it closed there: the next one opened as big as the display.
    s.test("window full screen: a mini-window in full screen leaves the size new ones take as it was; closed there, the next opens at that size; a screen-sized one kept from before opens at the default",
           timeout: 60, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Mini size", tree: [("m", []), ("n", []), ("o", [])],
                                      urls: [try ctx.fixture("/tab", ["n": "73"]), try ctx.fixture("/tab", ["n": "74"]),
                                             try ctx.fixture("/tab", ["n": "75"])])
      let saved = app.defaults.string(forKey: MiniWindowRegistry.sizeKey)
      ctx.onCleanup { app.defaults.set(saved, forKey: MiniWindowRegistry.sizeKey) }
      let windowed = NSSize(width: 640, height: 520)
      app.defaults.set(NSStringFromSize(windowed), forKey: MiniWindowRegistry.sizeKey)
      let id = t["m"], next = t["n"]
      try await ctx.clickRow(d, w, id)
      await d.e2eOpenMiniWindow(tabID: id)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: id) != nil }
      // Held weakly past the close: a closed one must be freed, not only kept off screen.
      weak var closedMini: NSWindow?
      weak var closedController: NSWindowController?
      do {
        let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: id), "mini-window")
        closedMini = mini
        closedController = mini.windowController
        ctx.onCleanup {
          for tab in app.effects.miniWindows.tabs { app.effects.miniWindows.close(tabID: tab.id) }
        }
        ctx.expectEqual(mini.frame.size, windowed, "it opens at the kept size")
        try await ctx.env.ensureForeground(mini)
        mini.toggleFullScreen(nil)
        try await ctx.waitUntil("the mini-window is in full screen", timeout: 8) {
          mini.styleMask.contains(.fullScreen) && mini.frame.width > windowed.width
        }
        // Negative soak: verify entering full screen does not overwrite the saved windowed size.
        _ = await ctx.poll(timeout: 0.5) { app.defaults.string(forKey: MiniWindowRegistry.sizeKey) != NSStringFromSize(windowed) }
        ctx.expectEqual(app.defaults.string(forKey: MiniWindowRegistry.sizeKey), NSStringFromSize(windowed),
                        "in full screen the size new ones take is still the windowed one")
        // Closed as the close light closes it, while it is still going into full screen (before `didEnterFullScreen`).
        app.effects.miniWindows.close(tabID: try ctx.unwrap(UUID(uuidString: id), "page id"))
      }
      try await ctx.waitUntil("its window closes", timeout: 8) { d.e2eMiniWindow(tabID: id) == nil }
      try await ctx.waitUntil("out of its full-screen Space", timeout: 8) { !NSApp.windows.contains { $0.styleMask.contains(.fullScreen) } }
      // And it stays closed: closed while still going into full screen, AppKit finished the entry, took it back out and
      // ordered it back in as the exit ended and again on the Space change after, empty, and a Dock click then brought
      // nothing back (`BrowserWindows.hasWindowOnScreen`).
      @MainActor func miniOnScreen() -> [String] {
        NSApp.windows.filter { $0 is MiniWindow && $0.isVisible }.map { "\(NSStringFromRect($0.frame)) delegate \($0.delegate != nil)" }
      }
      let gone = await ctx.poll(timeout: 4) { miniOnScreen().isEmpty }
      // Negative soak past the exit's end and subsequent Space change: no ghost mini-window may reorder on screen.
      _ = await ctx.poll(timeout: 1.5) { !miniOnScreen().isEmpty }
      ctx.expect(gone && miniOnScreen().isEmpty, "no mini-window is left on screen after it closed in full screen",
                 miniOnScreen().joined(separator: "; "))
      ctx.expect(w.isVisible && !w.isMiniaturized, "the browser window is still on screen")
      if let screen = w.screen { ctx.captureScreen(screen, "mini-window-closed-in-full-screen-desktop") }
      // And freed once it's out: its controller let go at the close; Dew's observer and timer hold it weakly.
      let freed = await ctx.poll(timeout: 10) { closedMini == nil }
      let held = closedMini.map { window in
        "still held: visible \(window.isVisible), in the app's windows \(NSApp.windows.contains(window)), retain count "
          + "\(CFGetRetainCount(window)), its controller \(closedController == nil ? "freed" : "still held")"
      }
      ctx.expect(freed, "the closed mini-window is freed", held ?? "")
      try await ctx.clickRow(d, w, next)
      await d.e2eOpenMiniWindow(tabID: next)
      try await ctx.waitUntil("the next mini-window opens", timeout: 3) { d.e2eMiniWindow(tabID: next) != nil }
      let second = try ctx.unwrap(d.e2eMiniWindow(tabID: next), "the next mini-window")
      ctx.expectEqual(second.frame.size, windowed, "the next one opens at the windowed size, not the screen's")
      // A size kept by the old code from full screen (as big as a display) opens at the default, inside the display.
      app.defaults.set(NSStringFromSize(NSSize(width: 5000, height: 5000)), forKey: MiniWindowRegistry.sizeKey)
      let third = t["o"]
      try await ctx.clickRow(d, w, third)
      await d.e2eOpenMiniWindow(tabID: third)
      try await ctx.waitUntil("a third mini-window opens", timeout: 3) { d.e2eMiniWindow(tabID: third) != nil }
      let opened = try ctx.unwrap(d.e2eMiniWindow(tabID: third), "the third mini-window")
      ctx.expectEqual(opened.frame.size, Metrics.miniWindowDefault, "a screen-sized kept size opens at the default")
      let visible = try ctx.unwrap(opened.screen?.visibleFrame, "its display")
      ctx.expect(visible.contains(opened.frame), "it's inside its display's usable area",
                 "\(NSStringFromRect(opened.frame)) in \(NSStringFromRect(visible))")
    }

    // The same AppKit path for a browser window: a second one closed while it was still going into full
    // screen (⇧⌘W or its close light within about half a second of ⌃⌘F) came back as the exit ended, with its old
    // contents and no controller, became key, and was never freed. The last one's close quits Dew, so it takes two.
    s.test("window full screen: a second browser window closed while going into full screen stays closed and is freed",
           timeout: 60, requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let first = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let windows = try ctx.unwrap(first.services.windows, "windows")
      /// Browser windows on screen that Dew no longer has (closed ones).
      @MainActor func closedOnScreen() -> [NSWindow] {
        NSApp.windows.filter { win in win is MainWindow && win.isVisible && !windows.open.contains { $0.window === win } }
      }
      // macOS 26.6 stopped the entry where the close came and kept the Dock hidden, even after Dew quit: the specs after
      // ran without it. Put back as it was should it stay hidden.
      let dockAtStart = E2EDock.shown()
      ctx.onCleanup {
        for other in windows.open where other !== first { other.window?.close() }
        for ghost in closedOnScreen() { ghost.orderOut(nil) }   // without the guard, so the specs after aren't hit
        try? await ctx.env.ensureForeground(w)
        if dockAtStart, !E2EDock.shown(), await E2EDock.restartIfHiddenAgainstItsSetting() {
          ctx.log("the Dock stayed hidden: restarted it, shown again \(await ctx.poll(timeout: 5) { E2EDock.shown() })")
        }
      }
      // Held weakly past the close: a closed one must be freed, not only kept off screen.
      weak var closed: NSWindow?
      weak var closedController: NSWindowController?
      do {
        let second = try ctx.unwrap(windows.openNewWindow(presentsSearch: false), "a second browser window")
        try await ctx.waitUntil("the second window opens", timeout: 4) { windows.open.count == 2 && second.window?.isVisible == true }
        let w2 = try ctx.unwrap(second.window, "the second window")
        closed = w2
        closedController = w2.windowController
        try await ctx.env.ensureForeground(w2)
        let entry = Entry()
        let center = NotificationCenter.default
        let start = CACurrentMediaTime()
        var tokens = [
          center.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: w2, queue: .main) { _ in
            MainActor.assumeIsolated { entry.started = true }
          },
          center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: w2, queue: .main) { _ in
            MainActor.assumeIsolated { entry.ended = true }
          },
        ]
        // What AppKit's transition did, for a failure's log.
        for name in [NSWindow.willEnterFullScreenNotification, NSWindow.didEnterFullScreenNotification, NSWindow.willExitFullScreenNotification,
                     NSWindow.didExitFullScreenNotification, NSWindow.willCloseNotification] {
          tokens.append(center.addObserver(forName: name, object: w2, queue: .main) { _ in
            MainActor.assumeIsolated { ctx.log("\(name.rawValue) at \(Int((CACurrentMediaTime() - start) * 1000)) ms") }
          })
        }
        let observers = tokens
        ctx.onCleanup { observers.forEach(center.removeObserver) }
        w2.toggleFullScreen(nil)
        try await ctx.waitUntil("it starts going into full screen", timeout: 8) { entry.started }
        await ctx.sleep(0.05)  // mid-entry delay so close lands while entering full screen
        // Closed as ⇧⌘W and its close light close it with another window open, before `didEnterFullScreen`.
        ctx.expect(!entry.ended, "it's closed while still going into full screen (the case this checks)")
        windows.close(second)
        try await ctx.waitUntil("the browser window closes", timeout: 8) { second.isClosed }
      }
      try await ctx.waitUntil("out of its full-screen Space", timeout: 8) { !NSApp.windows.contains { $0.styleMask.contains(.fullScreen) } }
      // And it stays closed: past the exit's end and the Space change after, AppKit's two order-ins.
      @MainActor func describe() -> String {
        closedOnScreen().map { "\(NSStringFromRect($0.frame)) key \($0.isKeyWindow) alpha \($0.alphaValue)" }.joined(separator: "; ")
      }
      let gone = await ctx.poll(timeout: 4) { closedOnScreen().isEmpty }
      // Negative soak past the exit's end and subsequent Space change: no closed browser window may reorder on screen.
      _ = await ctx.poll(timeout: 1.5) { !closedOnScreen().isEmpty }
      ctx.expect(gone && closedOnScreen().isEmpty, "no closed browser window is left on screen", describe())
      ctx.expect(!(NSApp.keyWindow.map { win in win is MainWindow && !windows.open.contains { $0.window === win } } ?? false),
                 "the closed browser window isn't key")
      ctx.expect(w.isVisible && !w.isMiniaturized, "the first browser window is still on screen")
      if let screen = w.screen { ctx.captureScreen(screen, "browser-window-closed-going-into-full-screen-desktop") }
      let freed = await ctx.poll(timeout: 10) { closed == nil }
      let held = closed.map { window in
        "still held: visible \(window.isVisible), in the app's windows \(NSApp.windows.contains(window)), retain count "
          + "\(CFGetRetainCount(window)), its controller \(closedController == nil ? "freed" : "still held")"
      }
      ctx.expect(freed, "the closed browser window is freed", held ?? "")
      if dockAtStart {
        ctx.expect(await ctx.poll(timeout: 5) { E2EDock.shown() }, "the Dock shows again, as before the full screen")
      }
    }

    // Typing in the mini-window while it leaves full screen is the user going on with it, not choosing
    // another window: macOS's handoff to the browser window is still undone, and ⌃⌘F pressed next (to the real key
    // window) puts the mini-window back in full screen.
    s.test("window full screen: keys typed in a mini-window as it leaves full screen keep it the keyboard; ⌃⌘F puts it back in",
           timeout: 120, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Mini typing", tree: [("m", [])], urls: [try ctx.fixture("/tab", ["n": "74"])])
      let id = t["m"]
      let tabID = try ctx.unwrap(UUID(uuidString: id), "page id")
      try await ctx.clickRow(d, w, id)
      let b = try await ctx.readyBrowser(d, w, id)
      await d.e2eOpenMiniWindow(tabID: id)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: id) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: id), "mini-window")
      try await ctx.waitUntil("page shown in the mini-window", timeout: 3) { b.view.window === mini }
      ctx.onCleanup {
        for window in [mini, w] where window.styleMask.contains(.fullScreen) {
          window.toggleFullScreen(nil)
          _ = await ctx.poll(timeout: 6) { !window.styleMask.contains(.fullScreen) }
          await settleWindowLayers(ctx, in: window)
        }
        app.effects.miniWindows.close(tabID: tabID)
      }
      @MainActor func key() -> String { NSApp.keyWindow === mini ? "mini" : NSApp.keyWindow === w ? "browser" : NSApp.keyWindow == nil ? "none" : "other" }
      let times = Times()
      let center = NotificationCenter.default
      let fsTokens = [
        center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: mini, queue: .main) { _ in
          MainActor.assumeIsolated { times.entered = ProcessInfo.processInfo.systemUptime }
        },
        center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: mini, queue: .main) { _ in
          MainActor.assumeIsolated { times.exitEnded = ProcessInfo.processInfo.systemUptime }
        },
      ]
      ctx.onCleanup { fsTokens.forEach(center.removeObserver) }
      try await ctx.env.ensureForeground(mini)
      var failures: [String] = []
      for round in 1...3 {
        mini.makeKeyAndOrderFront(nil)
        try await ctx.env.ensureForeground(mini)
        let enteredAt = ProcessInfo.processInfo.systemUptime
        await E2EInput.press("f", modifiers: [.control, .command], in: mini)
        guard await ctx.poll(timeout: 8, { mini.styleMask.contains(.fullScreen) && times.entered >= enteredAt }) else {
          failures.append("round \(round): the mini-window didn't go full screen"); break
        }
        await settleWindowLayers(ctx, in: mini)
        let exitedAt = ProcessInfo.processInfo.systemUptime
        await E2EInput.press("f", modifiers: [.control, .command], in: mini)
        // Keystroke cadence in the mini-window's page during the exit animation (↓ scrolls it).
        for _ in 0..<3 {
          await ctx.sleep(0.08)
          await E2EInput.press(.downArrow, in: mini)
        }
        _ = await ctx.poll(timeout: 8) { !mini.styleMask.contains(.fullScreen) && times.exitEnded >= exitedAt }
        await ctx.sleep(1.6)  // wait past ExitKeyKeeper's 1.5 s post-exit window
        ctx.log("round \(round): typed in it during the exit; 1.6 s after, the key window is \(key())")
        // ⌃⌘F to whichever window has the keyboard, as a person's would go.
        let backInAt = ProcessInfo.processInfo.systemUptime
        await E2EInput.press("f", modifiers: [.control, .command], in: NSApp.keyWindow ?? mini)
        let backIn = await ctx.poll(timeout: 8) { mini.styleMask.contains(.fullScreen) && times.entered >= backInAt }
        if !backIn {
          failures.append("round \(round): ⌃⌘F (key: \(key())) left the mini-window windowed; browser window full screen \(w.styleMask.contains(.fullScreen))")
          for window in [w, mini] where window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
            _ = await ctx.poll(timeout: 6) { !window.styleMask.contains(.fullScreen) }
            await settleWindowLayers(ctx, in: window)
          }
          continue
        }
        await settleWindowLayers(ctx, in: mini)
        let resetAt = ProcessInfo.processInfo.systemUptime
        mini.toggleFullScreen(nil)
        _ = await ctx.poll(timeout: 8) { !mini.styleMask.contains(.fullScreen) && times.exitEnded >= resetAt }
        await settleWindowLayers(ctx, in: mini)
      }
      ctx.expect(!w.styleMask.contains(.fullScreen), "the browser window stays out of full screen")
      ctx.expect(failures.isEmpty, "keys typed in the mini-window during its exit keep it the keyboard", failures.joined(separator: "; "))
    }

    // ⌘` (AppKit's window cycling) or a key equivalent pressed in the mini-window just after it left full
    // screen moves the keyboard to the browser window; the key was the mini-window's, and the keeper took the keyboard
    // back. A window the user picks with a key typed in the mini-window keeps the keyboard. A posted ⌘` doesn't cycle
    // windows (measured on a Mac: the browser window never became key), so the key is a key equivalent of a menu item
    // the test adds, whose action brings the browser window forward while the key is handled, as the cycling does.
    s.test("window full screen: a key in a mini-window just after its exit that brings the browser window forward leaves it key",
           timeout: 120, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Mini cycle", tree: [("m", [])], urls: [try ctx.fixture("/tab", ["n": "75"])])
      let id = t["m"]
      let tabID = try ctx.unwrap(UUID(uuidString: id), "page id")
      try await ctx.clickRow(d, w, id)
      let b = try await ctx.readyBrowser(d, w, id)
      await d.e2eOpenMiniWindow(tabID: id)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: id) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: id), "mini-window")
      try await ctx.waitUntil("page shown in the mini-window", timeout: 3) { b.view.window === mini }
      ctx.onCleanup {
        for window in [mini, w] where window.styleMask.contains(.fullScreen) {
          window.toggleFullScreen(nil)
          _ = await ctx.poll(timeout: 6) { !window.styleMask.contains(.fullScreen) }
          await settleWindowLayers(ctx, in: window)
        }
        app.effects.miniWindows.close(tabID: tabID)
      }
      @MainActor func key() -> String { NSApp.keyWindow === mini ? "mini" : NSApp.keyWindow === w ? "browser" : NSApp.keyWindow == nil ? "none" : "other" }
      let exit = Exit()
      let times = Times()
      let center = NotificationCenter.default
      let tokens = [center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: mini, queue: .main) { _ in MainActor.assumeIsolated { times.entered = ProcessInfo.processInfo.systemUptime } },
                    center.addObserver(forName: NSWindow.willExitFullScreenNotification, object: mini, queue: .main) { _ in MainActor.assumeIsolated { exit.running = true } },
                    center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: mini, queue: .main) { _ in MainActor.assumeIsolated { exit.running = false } }]
      ctx.onCleanup { tokens.forEach(center.removeObserver) }
      let bringer = E2EWindowBringer(w)
      let item = NSMenuItem(title: "E2E: bring the browser window forward", action: #selector(E2EWindowBringer.bring(_:)), keyEquivalent: "j")
      item.keyEquivalentModifierMask = [.control, .option, .command]
      item.target = bringer
      let menu = try ctx.unwrap(NSApp.mainMenu?.items.last?.submenu, "a menu to hold the item")
      menu.addItem(item)
      ctx.onCleanup { menu.removeItem(item) }
      var failures: [String] = []
      for round in 1...3 {
        mini.makeKeyAndOrderFront(nil)
        try await ctx.env.ensureForeground(mini)
        let enteredAt = ProcessInfo.processInfo.systemUptime
        await E2EInput.press("f", modifiers: [.control, .command], in: mini)
        guard await ctx.poll(timeout: 8, { mini.styleMask.contains(.fullScreen) && times.entered >= enteredAt }) else {
          failures.append("round \(round): the mini-window didn't go full screen"); break
        }
        await settleWindowLayers(ctx, in: mini)
        await E2EInput.press("f", modifiers: [.control, .command], in: mini)
        _ = await ctx.poll(timeout: 0.5) { exit.running }
        _ = await ctx.poll(timeout: 8, interval: 0.005) { !exit.running && !mini.styleMask.contains(.fullScreen) }
        await ctx.sleep(0.3)  // post-exit pause before cycling windows
        let before = key()
        // The key, to the key window as a person's would go: its action makes the browser window key (seen by it becoming
        // key, however briefly: the keeper must not take the keyboard back on the next turn).
        let became = Became()
        let token = center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: w, queue: .main) { _ in
          MainActor.assumeIsolated { became.browser += 1 }
        }
        let cycledFrom = NSApp.keyWindow ?? mini
        await E2EInput.press("j", modifiers: [.control, .option, .command], in: cycledFrom)
        let cycled = await ctx.poll(timeout: 1) { became.browser > 0 }
        center.removeObserver(token)
        // Negative soak past ExitKeyKeeper's 1.5 s window: browser window must stay key.
        _ = await ctx.poll(timeout: 1.6) { NSApp.keyWindow !== w }
        ctx.log("round \(round): before the key the key window was \(before); its action made the browser window key: \(cycled); 1.6 s later the key window is \(key())")
        if before != "mini" { failures.append("round \(round): the keyboard wasn't with the mini-window before the key (\(before))") }
        else if !cycled { failures.append("round \(round): the key's action didn't make the browser window key") }
        else if NSApp.keyWindow !== w { failures.append("round \(round): the key brought the browser window forward, and then the key window is \(key())") }
      }
      ctx.expect(!w.styleMask.contains(.fullScreen), "the browser window stays out of full screen")
      ctx.expect(failures.isEmpty, "a window picked with a key typed in the mini-window keeps the keyboard", failures.joined(separator: "; "))
    }

    // Found: the mini-window took the keyboard back from a window the user (or the app) chose while
    // it left full screen. A click on the browser window during the exit animation, and the app bringing the browser
    // window forward right after the exit (as a link from another app does), keep that window key.
    s.test("window full screen: leaving a mini-window's full screen, a window chosen during or right after the exit stays key",
           timeout: 150, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let windows = try ctx.unwrap(app.services.windows, "windows")
      let t = try await ctx.workspace(d, "Mini choice", tree: [("m", [])], urls: [try ctx.fixture("/tab", ["n": "73"])])
      let id = t["m"]
      let tabID = try ctx.unwrap(UUID(uuidString: id), "page id")
      try await ctx.clickRow(d, w, id)
      let b = try await ctx.readyBrowser(d, w, id)
      await d.e2eOpenMiniWindow(tabID: id)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: id) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: id), "mini-window")
      try await ctx.waitUntil("page shown in the mini-window", timeout: 3) { b.view.window === mini }
      ctx.onCleanup {
        for window in [mini, w] where window.styleMask.contains(.fullScreen) {
          window.toggleFullScreen(nil)
          _ = await ctx.poll(timeout: 6) { !window.styleMask.contains(.fullScreen) }
          await settleWindowLayers(ctx, in: window)
        }
        app.effects.miniWindows.close(tabID: tabID)
      }
      @MainActor func key() -> String { NSApp.keyWindow === mini ? "mini" : NSApp.keyWindow === w ? "browser" : NSApp.keyWindow == nil ? "none" : "other" }
      // Whether the mini-window's exit is still under way when the click lands (logged).
      let exit = Exit()
      let times = Times()
      let center = NotificationCenter.default
      let tokens = [center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: mini, queue: .main) { _ in MainActor.assumeIsolated { times.entered = ProcessInfo.processInfo.systemUptime } },
                    center.addObserver(forName: NSWindow.willExitFullScreenNotification, object: mini, queue: .main) { _ in MainActor.assumeIsolated { exit.running = true } },
                    center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: mini, queue: .main) { _ in MainActor.assumeIsolated { exit.running = false } }]
      ctx.onCleanup { tokens.forEach(center.removeObserver) }
      @MainActor func transitionsRunning(_ window: NSWindow) -> Bool { exit.running }
      /// A point of the browser window the mini-window doesn't cover, in its page area's lower part (away from the sidebar
      /// and the top bar; window coordinates, from the bottom).
      @MainActor func browserPoint() -> NSPoint? {
        guard let content = w.contentView else { return nil }
        for (fx, fy) in [(0.9, 0.12), (0.6, 0.12), (0.9, 0.5), (0.6, 0.3)] {
          let p = NSPoint(x: content.bounds.width * fx, y: content.bounds.height * fy)
          if !mini.frame.contains(w.convertPoint(toScreen: p)) { return p }
        }
        return nil
      }
      /// Into full screen from the key mini-window, settled.
      @MainActor func enter() async throws {
        mini.makeKeyAndOrderFront(nil)
        try await ctx.env.ensureForeground(mini)
        let enteredAt = ProcessInfo.processInfo.systemUptime
        await E2EInput.press("f", modifiers: [.control, .command], in: mini)
        try await ctx.waitUntil("the mini-window in full screen", timeout: 8) { mini.styleMask.contains(.fullScreen) && times.entered >= enteredAt }
        await settleWindowLayers(ctx, in: mini)
        await ctx.sleep(0.6)  // macOS Space settle after didEnterFullScreenNotification before exiting
      }
      var failures: [String] = []
      // 1. A click on the browser window 150 ms into the exit animation (the point taken while the mini-window is windowed:
      // in full screen it covers the screen).
      let point = try ctx.unwrap(browserPoint(), "a point of the browser window outside the mini-window")
      try await enter()
      let takeBacksBefore = ExitKeyKeeper.takeBacks, notedBefore = ExitKeyKeeper.notedInputs
      let miniKey = MiniKey()
      let miniKeyToken = center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: mini, queue: .main) { _ in
        MainActor.assumeIsolated { miniKey.times.append(ProcessInfo.processInfo.systemUptime) }
      }
      ctx.onCleanup { center.removeObserver(miniKeyToken) }
      let clickedAt = ProcessInfo.processInfo.systemUptime
      await E2EInput.press("f", modifiers: [.control, .command], in: mini)
      await ctx.sleep(0.15)  // mid-exit delay to click the browser window 150 ms into the exit animation
      // While the window is in its transition the window server can take a click itself (it brings the browser window
      // forward, and no event reaches the app): to the app that's macOS handing the keyboard on, like Mission Control,
      // a known limit. Clicked again every 100 ms until a click has reached the app and the browser window is key, at
      // most 10 clicks; the swallowed ones are logged.
      var clicks = 0, reachedApp = false
      repeat {
        let noted = ExitKeyKeeper.notedInputs
        await E2EInput.click(at: point, in: w)
        clicks += 1
        _ = await ctx.poll(timeout: 0.1) { NSApp.keyWindow === w && ExitKeyKeeper.notedInputs > noted }
        reachedApp = reachedApp || ExitKeyKeeper.notedInputs > noted
      } while (NSApp.keyWindow !== w || !reachedApp) && clicks < 10
      let chosenWhileExiting = mini.styleMask.contains(.fullScreen) || transitionsRunning(mini)
      ctx.log("clicked during the exit: \(clicks) clicks until one reached the app with the browser window key (\(key())), the exit \(chosenWhileExiting ? "still running" : "over")")
      if NSApp.keyWindow !== w || !reachedApp { failures.append("\(clicks) clicks on the browser window during the exit: none reached the app with it key") }
      _ = await ctx.poll(timeout: 8) { !mini.styleMask.contains(.fullScreen) && !exit.running }
      // Negative soak past ExitKeyKeeper's 1.5 s window: browser window must stay key.
      _ = await ctx.poll(timeout: 1.5) { NSApp.keyWindow !== w }
      ctx.log("clicked during the exit: 1.5 s after the exit the key window is \(key()); the keeper took it back \(ExitKeyKeeper.takeBacks - takeBacksBefore)×, the windows noted \(ExitKeyKeeper.notedInputs - notedBefore) clicks / keys; "
              + "the mini-window became key again " + (miniKey.times.isEmpty ? "never" : miniKey.times.map { String(format: "%.0f ms", ($0 - clickedAt) * 1000) }.joined(separator: ", ") + " after the first click"))
      if NSApp.keyWindow !== w { failures.append("clicked on the browser window during the exit, the key window is \(key())") }
      // 2. The app brings the browser window forward right after the exit (a link from another app, a workspace switch): as
      // soon as the exit has ended (its notification; the style mask changes before).
      try await enter()
      await E2EInput.press("f", modifiers: [.control, .command], in: mini)
      _ = await ctx.poll(timeout: 0.5) { exit.running }
      _ = await ctx.poll(timeout: 8, interval: 0.005) { !exit.running && !mini.styleMask.contains(.fullScreen) }
      windows.bringForward(app)
      // Negative soak past ExitKeyKeeper's 1.5 s window: browser window must stay key.
      _ = await ctx.poll(timeout: 1.5) { NSApp.keyWindow !== w }
      ctx.log("brought forward right after the exit: key window \(key())")
      if NSApp.keyWindow !== w { failures.append("the browser window brought forward right after the exit, the key window is \(key())") }
      ctx.expect(!w.styleMask.contains(.fullScreen), "the browser window stays out of full screen")
      ctx.expect(failures.isEmpty, "a window chosen while the mini-window leaves full screen stays key", failures.joined(separator: "; "))
    }

    // Reported with a screenshot: in full screen the menu bar, and the title bar macOS slides down
    // under it, covered the docked top bar (only a floating bar moved down); and that title bar had no
    // green button to leave full screen with. The pointer goes to the screen's top for real
    // (`E2EInput.hover`).
    s.test("window full screen: the menu bar showing takes a docked top bar below the title bar, which has the green button",
           timeout: 60, requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let layout = app.layout
      let autoHide = layout.autoHideTopBar, focusMode = app.focus.focusMode
      if focusMode { app.setFocusMode(false) }
      layout.autoHideTopBar = false
      ctx.onCleanup {
        layout.autoHideTopBar = autoHide
        if focusMode { app.setFocusMode(true) }
        if w.styleMask.contains(.fullScreen) {
          w.toggleFullScreen(nil)
          _ = await ctx.poll(timeout: 6) { !w.styleMask.contains(.fullScreen) }
          await settleWindowLayers(ctx, in: w)
        }
      }
      let entry = Entry()
      let enterToken = NotificationCenter.default.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: w, queue: .main) { _ in
        MainActor.assumeIsolated { entry.ended = true }
      }
      ctx.onCleanup { NotificationCenter.default.removeObserver(enterToken) }
      try await ctx.env.ensureForeground(w)
      if !w.styleMask.contains(.fullScreen) {
        w.toggleFullScreen(nil)
        try await ctx.waitUntil("in full screen", timeout: 8) { w.styleMask.contains(.fullScreen) && app.isFullScreen && entry.ended }
      } else {
        try await ctx.waitUntil("in full screen", timeout: 8) { w.styleMask.contains(.fullScreen) && app.isFullScreen }
      }
      await settleWindowLayers(ctx, in: w)
      let screen = try ctx.unwrap(w.screen, "the window's screen")
      let content = try ctx.unwrap(w.contentView, "content view")

      @MainActor func screenRect(_ view: NSView) -> NSRect? { view.window?.convertToScreen(view.convert(view.bounds, to: nil)) }
      @MainActor func describe(_ kind: NSWindow.ButtonType) -> String {
        guard let b = kind == .zoomButton ? w.titleBarZoomButton : w.standardWindowButton(kind) else { return "none" }
        let chain = sequence(first: b as NSView, next: \.superview).filter(\.isHidden).map { String(describing: type(of: $0)) }
        return "hidden \(b.isHidden) (hidden in chain: \(chain)) alpha \(b.alphaValue) enabled \(b.isEnabled) "
          + "window \(b.window.map { String(describing: type(of: $0)) } ?? "nil") on screen \(screenRect(b).map { NSStringFromRect($0) } ?? "nil")"
      }
      @MainActor func logButtons(_ when: String) {
        for (name, kind) in [("close", NSWindow.ButtonType.closeButton), ("minimize", .miniaturizeButton), ("zoom", .zoomButton)] {
          ctx.log("\(when): \(name) \(describe(kind))")
        }
      }
      logButtons("full screen, menu bar hidden")
      ctx.expect(!layout.shiftTopBar, "nothing shifted before the pointer reaches the top")
      let barBefore = try ctx.unwrap(E2EViewFrames.frame("topbar.splitScreen", in: w), "the top bar's split-screen button")

      // The pointer at the screen's very top (above the window on a notched screen, whose window starts below the notch).
      let hasNotch = screen.safeAreaInsets.top > 0
      let top = w.convertPoint(fromScreen: NSPoint(x: screen.frame.midX, y: screen.frame.maxY - 1))
      await E2EInput.hover(to: top, in: w)
      try await ctx.waitUntil("the top bar shifts for the menu bar", timeout: 3) { layout.shiftTopBar }
      let shift = layout.shiftTopBarAmount(hasNotch: hasNotch)
      _ = await ctx.poll(timeout: 3) {
        guard let bar = E2EViewFrames.frame("topbar.splitScreen", in: w),
              abs((barBefore.minY - bar.minY) - shift) < 1 else { return false }
        let zoomReady = w.titleBarZoomButton.map { !$0.isHiddenOrHasHiddenAncestor && $0.alphaValue > 0 && $0.isEnabled } ?? false
        let titleBarReady = w.standardWindowButton(.closeButton)?.superview?.window?.isVisible == true
        return zoomReady && titleBarReady
      }
      try await self.windowAtRest(ctx, "top bar shifted for menu bar", in: w)
      if let titleBarWindow = w.titleBarZoomButton?.window, titleBarWindow !== w {
        await settleWindowLayers(ctx, in: titleBarWindow)
      }
      logButtons("menu bar shown")
      ctx.captureScreen(screen, "menu bar shown")
      let bar = try ctx.unwrap(E2EViewFrames.frame("topbar.splitScreen", in: w), "the top bar's split-screen button")
      ctx.log("notch \(hasNotch), shift \(shift); split-screen button \(NSStringFromRect(barBefore)) → \(NSStringFromRect(bar)) (content height \(content.bounds.height))")
      ctx.expect(abs((barBefore.minY - bar.minY) - shift) < 1, "the docked top bar moved down by the shift",
                 "moved \(barBefore.minY - bar.minY), shift \(shift)")
      if let close = w.standardWindowButton(.closeButton), let titleBar = close.superview, let titleBarOnScreen = screenRect(titleBar),
         titleBar.window?.isVisible == true, !close.isHiddenOrHasHiddenAncestor {
        let barOnScreen = w.convertToScreen(bar)
        ctx.log("title bar on screen \(NSStringFromRect(titleBarOnScreen)), split-screen button on screen \(NSStringFromRect(barOnScreen))")
        ctx.expect(barOnScreen.maxY <= titleBarOnScreen.minY + 1, "the top bar's buttons are below the title bar macOS shows",
                   "button top \(barOnScreen.maxY), title bar bottom \(titleBarOnScreen.minY)")
      } else {
        ctx.log("macOS showed no title bar with the stoplights")
      }
      let zoom = w.titleBarZoomButton
      ctx.expect(zoom.map { !$0.isHiddenOrHasHiddenAncestor && $0.alphaValue > 0 && $0.isEnabled } ?? false,
                 "the title bar has the green button, to leave full screen with", describe(.zoomButton))

      // Back down the page: the menu bar goes, and the bar with it.
      await E2EInput.hover(to: NSPoint(x: content.bounds.midX, y: content.bounds.midY), in: w)
      try await ctx.waitUntil("the shift ends away from the top", timeout: 3) { !layout.shiftTopBar }
      _ = await ctx.poll(timeout: 3) {
        E2EViewFrames.frame("topbar.splitScreen", in: w).map { abs($0.minY - barBefore.minY) < 1 } ?? false
      }
      try await self.windowAtRest(ctx, "top bar restored", in: w)
      let barAfter = try ctx.unwrap(E2EViewFrames.frame("topbar.splitScreen", in: w), "the top bar's split-screen button")
      ctx.expect(abs(barAfter.minY - barBefore.minY) < 1, "the top bar is back at the top")
    }

    // macOS draws the fig light's window menu in a process of its own (ThemeWidgetControlViewService): a window above
    // the rest on screen, no NSMenu of ours, and the app's own captures leave it out.
    @MainActor func menuWindows() -> [[String: Any]] {
      (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).filter {
        ($0[kCGWindowOwnerName as String] as? String) == "ThemeWidgetControlViewService"
          && ($0[kCGWindowLayer as String] as? Int ?? 0) >= NSWindow.Level.popUpMenu.rawValue
      }
    }

    // The fig light carries a system zoom button (`NativeZoomButtonNSView`), and while it's in the window the title bar's
    // own stays hidden: only the fig light shows. Its hover opens macOS's window menu, its click goes full screen, and
    // there the title bar has the green button: at the entry the fig light's button is still there, and
    // `standardWindowButton(.zoomButton)` answers with it (`titleBarZoomButton`).
    @MainActor func checkFigLight(_ ctx: E2EContext, _ window: NSWindow, _ name: String) async throws {
      try await ctx.env.ensureForeground(window)
      try await ctx.waitUntil("\(name): a fig light's button is in the window", timeout: 5) {
        window.standardWindowButton(.zoomButton) !== window.titleBarZoomButton
      }
      let titleBar = [window.standardWindowButton(.closeButton), window.standardWindowButton(.miniaturizeButton), window.titleBarZoomButton]
      ctx.expect(titleBar.allSatisfy { $0?.isHidden == true }, "\(name): the title bar's stoplights are hidden")
      ctx.expect(window.standardWindowButton(.zoomButton)?.isHidden == false, "\(name): the fig light's button isn't")
      // Its pictures are only saved, never checked, and wait for `--e2e-screen-capture` like the other window-server
      // captures: where the app holds Screen Recording (macOS 27), even a capture of our own window raises the "bypass
      // the private window picker" prompt, which only a person can answer, and seals the run INVALID (test Macs, 16 Nov).
      let captures = E2ECapture.screenCaptureRequested
      if captures {
        ctx.capture(window, "\(name)-fig-light-only")
      } else {
        ctx.log("\(name): no captures (\(E2ECapture.screenCaptureOptIn) turns them on)")
      }
      let fig = try ctx.unwrap(window.standardWindowButton(.zoomButton), "\(name): the fig light's button")
      let light = fig.convert(fig.bounds, to: nil)
      let center = NSPoint(x: light.midX, y: light.midY)
      let content = try ctx.unwrap(window.contentView, "\(name): content view")
      ctx.expect(content.hitTest(content.superview?.convert(center, from: nil) ?? center) === fig, "\(name): the fig light's button is what the pointer finds there")

      await E2EInput.hover(to: center, in: window)
      let opened = await ctx.poll(timeout: 4) { !menuWindows().isEmpty }
      ctx.expect(opened, "\(name): hovering the fig light opens macOS's window menu")
      let bounds = menuWindows().first.flatMap { ($0[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } }
      ctx.log("\(name): the window menu at \(bounds.map { NSStringFromRect($0) } ?? "nil"), the fig light at \(NSStringFromRect(window.convertToScreen(light)))")
      // macOS leaves Move & Resize and Fill & Arrange out for a window that can't move: the AppKit app's title-bar strip
      // made it unmovable under the pointer, and the menu showed Full Screen alone (about 50 pt tall; whole, over 200).
      ctx.expect(window.isMovable, "\(name): over the fig light the window stays movable, so the menu can tile it")
      ctx.expect((bounds?.height ?? 0) > 120, "\(name): the whole window menu (Move & Resize, Fill & Arrange, Full Screen)",
                 "menu \(bounds.map { NSStringFromRect($0) } ?? "nil")")
      await E2EInput.hover(to: NSPoint(x: content.bounds.midX, y: content.bounds.midY), in: window)
      _ = await ctx.poll(timeout: 3) { menuWindows().isEmpty }
      let times = Times()
      let nc = NotificationCenter.default
      let fsTokens = [
        nc.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main) { _ in
          MainActor.assumeIsolated { times.entered = ProcessInfo.processInfo.systemUptime }
        },
        nc.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { _ in
          MainActor.assumeIsolated { times.exitEnded = ProcessInfo.processInfo.systemUptime }
        },
      ]
      ctx.onCleanup { fsTokens.forEach(nc.removeObserver) }
      let enterStart = ProcessInfo.processInfo.systemUptime
      await E2EInput.hover(to: center, in: window)
      await E2EInput.click(at: center, in: window)
      try await ctx.waitUntil("\(name): the fig light's click goes full screen", timeout: 8) {
        window.styleMask.contains(.fullScreen) && times.entered >= enterStart
      }
      await settleWindowLayers(ctx, in: window)
      let zoom = try ctx.unwrap(window.titleBarZoomButton, "\(name): the title bar's zoom button")
      ctx.expect(!zoom.isHiddenOrHasHiddenAncestor && zoom.alphaValue > 0 && zoom.isEnabled, "\(name): in full screen the title bar has the green button",
                 "hidden \(zoom.isHidden), alpha \(zoom.alphaValue), enabled \(zoom.isEnabled)")
      let screen = try ctx.unwrap(window.screen, "\(name): the window's screen")
      await E2EInput.hover(to: window.convertPoint(fromScreen: NSPoint(x: screen.frame.midX, y: screen.frame.maxY - 1)), in: window)
      _ = await ctx.poll(timeout: 3) { zoom.window?.isVisible == true && !zoom.isHiddenOrHasHiddenAncestor }
      if let titleBarWindow = zoom.window, titleBarWindow !== window {
        await settleWindowLayers(ctx, in: titleBarWindow)
      }
      try await self.windowAtRest(ctx, "\(name): full-screen top hover settled", in: window)
      // Own-window captures only (`WindowServerCapture.windowImage`), and only with `captures`: a whole-screen shot always
      // raises the prompt above. In full screen the window covers the screen; the title bar macOS reveals there is a
      // window of ours of its own.
      if captures {
        ctx.capture(window, "\(name)-full-screen")
        if let titleBarWindow = zoom.window, titleBarWindow !== window {
          ctx.capture(titleBarWindow, "\(name)-full-screen-title-bar")
        } else {
          ctx.log("\(name): the title bar is in the window itself, captured with it")
        }
      }
      await E2EInput.hover(to: NSPoint(x: content.bounds.midX, y: content.bounds.midY), in: window)
      // Out of full screen with the pointer away, no glyph is lit: in full screen the lights are hidden, so the hover the
      // fig light's click left got no exit, and the glyphs came back lit.
      let exitStart = ProcessInfo.processInfo.systemUptime
      window.toggleFullScreen(nil)
      try await ctx.waitUntil("\(name): out of full screen again", timeout: 8) {
        !window.styleMask.contains(.fullScreen) && times.exitEnded >= exitStart
      }
      await settleWindowLayers(ctx, in: window)
      try await ctx.waitUntil("\(name): the fig light's button is back", timeout: 5) {
        window.standardWindowButton(.zoomButton) !== window.titleBarZoomButton
      }
      let shown = trafficLightGlyphsShown(of: try ctx.unwrap(window.standardWindowButton(.zoomButton), "\(name): the fig light's button"))
      ctx.expect(shown.count == 3 && !shown.contains(true), "\(name): out of full screen with the pointer away, the lights' glyphs are off",
                 "glyphs \(shown)")
    }

    /// Whether each of the AppKit app's stoplights shows its glyph, in the group holding the fig light's `button` (its
    /// `TrafficLights`, read by reflection: the state is the light's own), not another group of the window (the
    /// floating panel's header stays in it, transparent).
    @MainActor func trafficLightGlyphsShown(of button: NSView) -> [Bool] {
      guard let group = sequence(first: button, next: \.superview).first(where: { String(describing: type(of: $0)) == "TrafficLights" })
      else { return [] }
      return group.subviews.compactMap { light in Mirror(reflecting: light).children.first { $0.label == "shown" }?.value as? Bool }
    }

    s.test("window full screen: the fig light's hover opens the window menu, its click goes full screen, where the title bar has the green button",
           timeout: 60, requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      ctx.onCleanup {
        if w.styleMask.contains(.fullScreen) {
          w.toggleFullScreen(nil)
          _ = await ctx.poll(timeout: 6) { !w.styleMask.contains(.fullScreen) }
          await settleWindowLayers(ctx, in: w)
        }
      }
      try await checkFigLight(ctx, w, "browser")
    }

    s.test("window full screen: a mini-window's fig light opens the window menu and goes full screen, where its title bar has the green button",
           timeout: 60, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Mini fig light", tree: [("m", [])], urls: [try ctx.fixture("/tab", ["n": "76"])])
      let id = t["m"]
      let tabID = try ctx.unwrap(UUID(uuidString: id), "page id")
      try await ctx.clickRow(d, w, id)
      let b = try await ctx.readyBrowser(d, w, id)
      await d.e2eOpenMiniWindow(tabID: id)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: id) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: id), "mini-window")
      try await ctx.waitUntil("page shown in the mini-window", timeout: 3) { b.view.window === mini }
      ctx.onCleanup {
        if mini.styleMask.contains(.fullScreen) {
          mini.toggleFullScreen(nil)
          _ = await ctx.poll(timeout: 6) { !mini.styleMask.contains(.fullScreen) }
          await settleWindowLayers(ctx, in: mini)
        }
        app.effects.miniWindows.close(tabID: tabID)
      }
      mini.makeKeyAndOrderFront(nil)
      try await checkFigLight(ctx, mini, "mini-window")
    }

    // Behind a modal the fig light's system zoom button is hidden, not taken away: a new one is a whole view
    // (`ThemeWidgetView`), too much to make again on every modal's close.
    s.test("window: behind a modal the fig light's zoom button is hidden, and the same one shows again when it closes",
           timeout: 45, requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      try await ctx.env.ensureForeground(w)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let content = try ctx.unwrap(w.contentView, "content view")
      let away = NSPoint(x: content.bounds.midX, y: content.bounds.midY)
      ctx.onCleanup {
        system.env.modals.dismiss()
        await E2EInput.hover(to: away, in: w)
      }
      @MainActor func surfaces() -> [NativeZoomButtonNSView] {
        var found: [NativeZoomButtonNSView] = []
        func walk(_ view: NSView) {
          if let surface = view as? NativeZoomButtonNSView { found.append(surface) }
          view.subviews.forEach(walk)
        }
        if let root = w.contentView?.superview { walk(root) }
        return found
      }
      // Whether VoiceOver can reach the button: what the window's accessibility hit test finds under the light's center
      // (as VoiceOver does), followed up its parents. The button's own AX element can be a child or cell of the view,
      // so a walk down the tree comparing objects missed it on the test Mac.
      @MainActor func inAccessibilityTree(_ button: NSButton) -> Bool {
        let spot = w.convertToScreen(button.convert(button.bounds, to: nil))
        var element = w.accessibilityHitTest(NSPoint(x: spot.midX, y: spot.midY)) as AnyObject?
        var steps = 0
        while let current = element, steps < 50 {
          if current === button || current === button.cell { return true }
          element = current.accessibilityParent?() as AnyObject?
          steps += 1
        }
        return false
      }
      try await ctx.waitUntil("a fig light's button is in the window", timeout: 5) { surfaces().contains { !$0.isHiddenOrHasHiddenAncestor } }
      let before = surfaces().map(ObjectIdentifier.init)
      let surface = try ctx.unwrap(surfaces().first { !$0.isHiddenOrHasHiddenAncestor }, "the shown fig light's button")
      let button = try ctx.unwrap(surface.systemButton, "the system's zoom button inside it")
      let light = surface.convert(surface.bounds, to: nil)
      let center = NSPoint(x: light.midX, y: light.midY)
      ctx.expect(button.isEnabled, "shown, the button is enabled")
      ctx.expect(inAccessibilityTree(button), "shown, the button is in the window's accessibility tree")

      system.env.presentLazySearch()
      try await ctx.waitUntil("the command bar is up", timeout: 3) { app.isAnyModalShowing }
      try await ctx.waitUntil("behind it the fig light's button is hidden", timeout: 3) {
        surfaces().allSatisfy(\.isHiddenOrHasHiddenAncestor)
      }
      ctx.expectEqual(surfaces().map(ObjectIdentifier.init), before, "it's still in the window, not taken away")
      ctx.expect(!button.isEnabled, "hidden, the button is disabled")
      ctx.expect(!inAccessibilityTree(button), "hidden, the button isn't in the window's accessibility tree")
      // The button tracks the pointer itself (`ThemeWidgetView`): hidden, its hover must open no window menu.
      await E2EInput.hover(to: center, in: w)
      let openedBehind = await ctx.poll(timeout: 2) { !menuWindows().isEmpty }
      ctx.expect(!openedBehind, "hovering the fig light behind the command bar opens no window menu")
      await E2EInput.hover(to: away, in: w)
      _ = await ctx.poll(timeout: 3) { menuWindows().isEmpty }

      system.env.modals.dismiss()
      try await ctx.waitUntil("the command bar is gone", timeout: 3) { !app.isAnyModalShowing }
      try await ctx.waitUntil("the fig light's button shows again", timeout: 3) { surfaces().contains { !$0.isHiddenOrHasHiddenAncestor } }
      ctx.expectEqual(surfaces().map(ObjectIdentifier.init), before, "the same button, not a new one")
      ctx.expect(button.isEnabled, "shown again, the button is enabled again")
      ctx.expect(inAccessibilityTree(button), "shown again, the button is in the accessibility tree again")
      // And works as before: its hover opens the window menu.
      await E2EInput.hover(to: center, in: w)
      let opened = await ctx.poll(timeout: 4) { !menuWindows().isEmpty }
      ctx.expect(opened, "shown again, hovering the fig light opens macOS's window menu")
      await E2EInput.hover(to: away, in: w)
      _ = await ctx.poll(timeout: 3) { menuWindows().isEmpty }
    }

    // While the fig light's button is hidden behind a modal it's still the window's zoom button
    // (`standardWindowButton(.zoomButton)` answers with it), and it's disabled: Window ▸ Zoom must still zoom, and the
    // window losing and taking the keyboard back must not enable it again.
    s.test("window: behind a modal Window ▸ Zoom still zooms, and a key change leaves the hidden fig light's button off",
           timeout: 60, requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      try await ctx.env.ensureForeground(w)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let start = w.frame
      let other = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 240, height: 160), styleMask: [.titled],
                           backing: .buffered, defer: false)
      other.isReleasedWhenClosed = false
      ctx.onCleanup {
        other.orderOut(nil)
        system.env.modals.dismiss()
        if w.frame != start {
          w.setFrame(start, display: true)
          await settleWindowLayers(ctx, in: w)
        }
        w.makeKeyAndOrderFront(nil)
      }
      @MainActor func surfaces() -> [NativeZoomButtonNSView] {
        var found: [NativeZoomButtonNSView] = []
        func walk(_ view: NSView) {
          if let surface = view as? NativeZoomButtonNSView { found.append(surface) }
          view.subviews.forEach(walk)
        }
        if let root = w.contentView?.superview { walk(root) }
        return found
      }
      // Window ▸ Zoom (`MenuBarBuilder`) sends `performZoom(_:)` to the key window; the frame changes when it zooms.
      @MainActor func zoomChanges() async -> Bool {
        let before = w.frame
        w.performZoom(nil)
        return await ctx.poll(timeout: 3) { w.frame != before }
      }
      // The Window ▸ Zoom item as the menu bar validates it (the target AppKit finds for its nil-targeted action), so a
      // grayed-out item would show here: `performZoom(nil)` above skips menu validation.
      @MainActor func zoomItemEnabled() -> Bool? {
        func find(_ menu: NSMenu) -> NSMenuItem? {
          for item in menu.items {
            if item.action == #selector(NSWindow.performZoom(_:)) { return item }
            if let sub = item.submenu, let found = find(sub) { return found }
          }
          return nil
        }
        guard let main = NSApp.mainMenu, let item = find(main) else { return nil }
        guard let target = NSApp.target(forAction: #selector(NSWindow.performZoom(_:)), to: nil, from: item) else { return false }
        return (target as? NSMenuItemValidation)?.validateMenuItem(item) ?? true
      }
      try await ctx.waitUntil("a fig light's button is in the window", timeout: 5) { surfaces().contains { !$0.isHiddenOrHasHiddenAncestor } }
      let zoomItemWithoutModal = try ctx.unwrap(zoomItemEnabled(), "the Window menu's Zoom item")
      ctx.expect(zoomItemWithoutModal, "without a modal the Window menu's Zoom item is on")
      // Control, no modal: Window ▸ Zoom zooms here, and back.
      guard await zoomChanges() else { try ctx.skip("Window ▸ Zoom changes nothing on this screen without a modal") }
      try await self.windowAtRest(ctx, "window zoom settled", in: w)
      w.performZoom(nil)
      _ = await ctx.poll(timeout: 3) { w.frame == start }
      try await self.windowAtRest(ctx, "window unzoom settled", in: w)

      system.env.presentLazySearch()
      try await ctx.waitUntil("the command bar is up", timeout: 3) { app.isAnyModalShowing }
      try await ctx.waitUntil("behind it the fig light's button is hidden", timeout: 3) {
        surfaces().allSatisfy(\.isHiddenOrHasHiddenAncestor)
      }
      let buttons = surfaces().compactMap(\.systemButton)
      ctx.expect(!buttons.isEmpty && buttons.allSatisfy { !$0.isEnabled }, "hidden, the fig light's buttons are off")

      // The keyboard goes to another window and comes back, the command bar still up.
      other.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("the other window has the keyboard", timeout: 3) { other.isKeyWindow }
      w.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("the browser window has the keyboard again", timeout: 3) { w.isKeyWindow }
      other.orderOut(nil)
      // Negative soak: verify key change leaves the modal open and hidden fig-light buttons disabled.
      _ = await ctx.poll(timeout: 0.3) {
        !app.isAnyModalShowing || !surfaces().allSatisfy(\.isHiddenOrHasHiddenAncestor) || !buttons.allSatisfy { !$0.isEnabled }
      }
      ctx.expect(app.isAnyModalShowing, "the command bar is still up")
      ctx.expect(surfaces().allSatisfy(\.isHiddenOrHasHiddenAncestor), "after the key change the buttons are still hidden")
      ctx.expect(buttons.allSatisfy { !$0.isEnabled }, "after the key change the hidden buttons are still off")

      // Window ▸ Zoom behind the command bar: the menu item is on, and it zooms.
      ctx.expect(zoomItemEnabled() == true, "behind the command bar the Window menu's Zoom item is on (not grayed out)")
      let zoomed = await zoomChanges()
      ctx.expect(zoomed, "behind the command bar Window ▸ Zoom still zooms the window")
      if zoomed {
        try await self.windowAtRest(ctx, "window zoom behind modal settled", in: w)
        w.performZoom(nil)
        _ = await ctx.poll(timeout: 3) { w.frame == start }
      }

      system.env.modals.dismiss()
      try await ctx.waitUntil("the command bar is gone", timeout: 3) { !app.isAnyModalShowing }
      try await ctx.waitUntil("the fig light's button shows again", timeout: 3) { surfaces().contains { !$0.isHiddenOrHasHiddenAncestor } }
      ctx.expect(buttons.allSatisfy(\.isEnabled), "shown again, the buttons are on again")
    }

    // A hidden floating sidebar slides in at a window's left edge; in full screen it must too, at the screen's edge.
    // The real pointer (through the window server) pushed against the screen's left edge, as a hand does.
    s.test("window full screen: the real pointer at the screen's left edge reveals a hidden floating sidebar",
           timeout: 90, requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let layout = app.layout
      guard CGPreflightPostEventAccess() else { throw E2EEnvBlocked(description: "no event-posting access: real moves needed") }
      let (floating, shown) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel)
      let seen = SeenMoves()
      let monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { event in
        nonisolated(unsafe) let e = event
        MainActor.assumeIsolated {
          seen.last = e.locationInWindow
          seen.window = e.window.map { String(describing: type(of: $0)) } ?? "nil"
          seen.toMain = e.window === w
        }
        return event
      }
      ctx.onCleanup {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if w.styleMask.contains(.fullScreen) {
          w.toggleFullScreen(nil)
          _ = await ctx.poll(timeout: 6) { !w.styleMask.contains(.fullScreen) }
          await settleWindowLayers(ctx, in: w)
        }
        app.setLeftPanel(showing: shown, floating: floating)
      }
      let entry = Entry()
      let enterToken = NotificationCenter.default.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: w, queue: .main) { _ in
        MainActor.assumeIsolated { entry.ended = true }
      }
      ctx.onCleanup { NotificationCenter.default.removeObserver(enterToken) }
      if !w.styleMask.contains(.fullScreen) {
        try await ctx.env.ensureForeground(w)
        w.toggleFullScreen(nil)
        try await ctx.waitUntil("in full screen", timeout: 8) { w.styleMask.contains(.fullScreen) && app.isFullScreen && entry.ended }
      } else {
        try await ctx.waitUntil("in full screen", timeout: 8) { w.styleMask.contains(.fullScreen) && app.isFullScreen }
      }
      await settleWindowLayers(ctx, in: w)
      try await ctx.env.ensureForeground(w)
      app.setLeftPanel(showing: false, floating: true)
      try await self.sidebarAtRest(ctx, "floating sidebar hidden", in: w)
      let screen = try ctx.unwrap(w.screen, "the window's screen")
      let primaryTop = try ctx.unwrap(NSScreen.screens.first, "the main display").frame.maxY
      ctx.log("window frame \(NSStringFromRect(w.frame)), screen frame \(NSStringFromRect(screen.frame)), visible \(NSStringFromRect(screen.visibleFrame)), content \(NSStringFromRect(w.contentView?.frame ?? .zero)), key \(w.isKeyWindow), floating \(layout.leftPanelFloatingEnabled), shown \(layout.showLeftPanel)")
      /// A real move to `p` in screen points (bottom-left origin), through the window server.
      @MainActor func move(_ p: NSPoint) {
        E2ERealInput.post(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: p.x, y: primaryTop - p.y),
                mouseButton: .left))
      }
      let midY = screen.frame.midY
      let from = NSPoint(x: screen.frame.midX, y: midY)
      // 60 Hz real pointer glide to the screen's left edge, then held there. Posted moves aren't held at the
      // edge as a hand's are (one at -40 arrives at -40), so the test stops exactly at the edge itself.
      let to = NSPoint(x: screen.frame.minX, y: midY)
      for i in 1...24 {
        let k = CGFloat(i) / 24
        move(NSPoint(x: from.x + (to.x - from.x) * k, y: midY))
        await ctx.sleep(1.0 / 60)
      }
      for _ in 0..<6 { move(to); await ctx.sleep(1.0 / 60) }
      let revealed = await ctx.poll(timeout: 2) { layout.showLeftPanel }
      let pointer = NSEvent.mouseLocation
      ctx.log("pointer at screen \(NSStringFromPoint(pointer)), in window \(NSStringFromPoint(w.convertPoint(fromScreen: pointer))); last move seen \(seen.last.map(NSStringFromPoint) ?? "none") in \(seen.window) (main window: \(seen.toMain)); key \(w.isKeyWindow); revealed \(revealed)")
      ctx.expect(revealed, "the pointer at the screen's left edge in full screen reveals the hidden floating sidebar",
                 "window \(NSStringFromRect(w.frame)), screen \(NSStringFromRect(screen.frame)), last move \(seen.last.map(NSStringFromPoint) ?? "none") in \(seen.window)")
    }

    // Where macOS hands the moves at the screen's left edge to the Dock on that side, or the pointer goes on onto a
    // display beyond that edge without stopping, Dew hears no move at the edge, and the hidden floating sidebar never
    // comes in. The real cursor is moved there without a move (a warp), as the Dock or the other display leaves it.
    s.test("window edge reveal: in full screen the pointer at the left edge with no move to say so reveals a hidden floating sidebar",
           timeout: 90, requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let layout = app.layout
      guard CGPreflightPostEventAccess() else { throw E2EEnvBlocked(description: "no event-posting access: real moves needed") }
      let (floating, shown) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel)
      EdgeRevealController.usesLivePointer = true
      ctx.onCleanup {
        EdgeRevealController.usesLivePointer = !TestLaunch.isE2E()
        if w.styleMask.contains(.fullScreen) {
          w.toggleFullScreen(nil)
          _ = await ctx.poll(timeout: 6) { !w.styleMask.contains(.fullScreen) }
          await ctx.sleep(1)
        }
        app.setLeftPanel(showing: shown, floating: floating)
      }
      if !w.styleMask.contains(.fullScreen) {
        try await ctx.env.ensureForeground(w)
        w.toggleFullScreen(nil)
      }
      try await ctx.waitUntil("in full screen", timeout: 8) { w.styleMask.contains(.fullScreen) && app.isFullScreen }
      await ctx.sleep(1.5)
      try await ctx.env.ensureForeground(w)
      app.setLeftPanel(showing: false, floating: true)
      await ctx.sleep(0.8)
      let screen = try ctx.unwrap(w.screen, "the window's screen")
      let input = EdgeTestPointer(primaryTop: try ctx.unwrap(NSScreen.screens.first, "the main display").frame.maxY)
      let f = screen.frame
      await input.glide(ctx, from: NSPoint(x: f.midX, y: f.midY), to: NSPoint(x: f.minX + 40, y: f.midY))
      input.warp(NSPoint(x: f.minX, y: f.midY))
      let revealed = await ctx.poll(timeout: 1.5) { layout.showLeftPanel }
      await ctx.sleep(0.3)
      ctx.captureScreen(screen, "full screen, the pointer at the left edge with no move")
      ctx.expect(revealed, "the pointer at the screen's left edge, with no move there, reveals the hidden floating sidebar",
                 "pointer \(NSStringFromPoint(NSEvent.mouseLocation)), screen \(NSStringFromRect(f))")
    }

    // A window near the screen's left edge: past the window's edge, short of the screen's, the pointer can rest over the
    // Dock's icons or another app's window, which reveal nothing (only real moves count there, as before). Pushed on to
    // the screen's edge, where the Dock on that side takes the moves, the resting pointer reveals it, even arriving with no
    // move on the way; it hides again beside the window.
    s.test("window edge reveal: a window near the screen's left edge reveals a hidden floating sidebar for the resting pointer at the screen's edge, not short of it",
           timeout: 90, requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let layout = app.layout
      guard CGPreflightPostEventAccess() else { throw E2EEnvBlocked(description: "no event-posting access: real moves needed") }
      let (floating, shown, frame0) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel, w.frame)
      EdgeRevealController.usesLivePointer = true
      ctx.onCleanup {
        EdgeRevealController.usesLivePointer = !TestLaunch.isE2E()
        w.setFrame(frame0, display: true)
        app.setLeftPanel(showing: shown, floating: floating)
      }
      try await ctx.env.ensureForeground(w)
      let main = try ctx.unwrap(NSScreen.screens.first, "the main display")
      let visible = main.visibleFrame
      w.setFrame(NSRect(x: main.frame.minX + 120, y: visible.minY + 40, width: min(1000, visible.width - 240),
                        height: min(700, visible.height - 80)), display: true)
      await ctx.sleep(0.5)
      try await ctx.env.ensureForeground(w)
      app.setLeftPanel(showing: false, floating: true)
      await ctx.sleep(0.8)
      let input = EdgeTestPointer(primaryTop: main.frame.maxY)
      let wf = w.frame
      let y = wf.midY
      let screenEdge = main.frame.minX
      await input.glide(ctx, from: NSPoint(x: wf.minX + 400, y: y), to: NSPoint(x: wf.minX + 60, y: y))
      // Short of the window's edge: nothing, as before.
      input.warp(NSPoint(x: wf.minX + 10, y: y))
      await ctx.sleep(0.6)
      ctx.expect(!layout.showLeftPanel, "the pointer 10 pt short of the window's left edge leaves the sidebar hidden")
      // Past the window's edge, short of the screen's, at rest with no move there.
      input.warp(NSPoint(x: wf.minX - 20, y: y))
      await ctx.sleep(0.8)
      ctx.expect(!layout.showLeftPanel,
                 "the pointer resting 20 pt past the window's left edge, short of the screen's, with no move there, leaves the sidebar hidden",
                 "pointer \(NSStringFromPoint(NSEvent.mouseLocation)), window \(NSStringFromRect(wf))")
      // On to the screen's edge, 10 pt every 16 ms with no move: nothing on the way; at rest there, it comes in.
      await input.glide(ctx, from: NSPoint(x: wf.minX + 300, y: y), to: NSPoint(x: wf.minX + 60, y: y))
      await ctx.sleep(0.3)
      var shownOnTheWay = false
      var x = wf.minX + 60
      while x > screenEdge {
        input.warp(NSPoint(x: x, y: y))
        await ctx.sleep(1.0 / 60)
        shownOnTheWay = shownOnTheWay || layout.showLeftPanel
        x -= 10
      }
      input.warp(NSPoint(x: screenEdge, y: y))
      ctx.expect(!shownOnTheWay, "a pointer on its way to the screen's edge, with no move there, reveals nothing on the way")
      let revealed = await ctx.poll(timeout: 1.5) { layout.showLeftPanel }
      await ctx.sleep(0.3)
      ctx.captureScreen(main, "the pointer at the screen's left edge, 120 pt past the window's, with no move")
      ctx.expect(revealed, "the pointer resting at the screen's left edge, 120 pt past the window's, with no move there, reveals the hidden floating sidebar",
                 "pointer \(NSStringFromPoint(NSEvent.mouseLocation)), window \(NSStringFromRect(wf))")
      guard revealed else { return }
      // Below the window, still with no move.
      input.warp(NSPoint(x: screenEdge, y: wf.minY - 30))
      let hidden = await ctx.poll(timeout: 1.5) { !layout.showLeftPanel }
      ctx.expect(hidden, "the pointer below the window, with no move there, hides it again")
    }

    // A mouse button held is someone's drag (a text selection, a link dragged out), never a push onto the edge: at the
    // screen's edge with no move, the hidden sidebar stays hidden until the button is let go there. The press comes
    // inside the band where the pointer is read (the last move 60 pt in), so the reads are running.
    s.test("window edge reveal: in full screen a held mouse button at the left edge with no move to say so leaves a hidden floating sidebar hidden",
           timeout: 90, requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let layout = app.layout
      guard CGPreflightPostEventAccess() else { throw E2EEnvBlocked(description: "no event-posting access: real moves needed") }
      let (floating, shown) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel)
      let main = try ctx.unwrap(NSScreen.screens.first, "the main display")
      let input = EdgeTestPointer(primaryTop: main.frame.maxY)
      let held = HeldPoint()
      EdgeRevealController.usesLivePointer = true
      ctx.onCleanup {
        if let at = held.point { input.button(.leftMouseUp, at: at) }
        EdgeRevealController.usesLivePointer = !TestLaunch.isE2E()
        if w.styleMask.contains(.fullScreen) {
          w.toggleFullScreen(nil)
          _ = await ctx.poll(timeout: 6) { !w.styleMask.contains(.fullScreen) }
          await ctx.sleep(1)
        }
        app.setLeftPanel(showing: shown, floating: floating)
      }
      if !w.styleMask.contains(.fullScreen) {
        try await ctx.env.ensureForeground(w)
        w.toggleFullScreen(nil)
      }
      try await ctx.waitUntil("in full screen", timeout: 8) { w.styleMask.contains(.fullScreen) && app.isFullScreen }
      await ctx.sleep(1.5)
      try await ctx.env.ensureForeground(w)
      app.setLeftPanel(showing: false, floating: true)
      await ctx.sleep(0.8)
      let f = try ctx.unwrap(w.screen, "the window's screen").frame
      let start = NSPoint(x: f.minX + 60, y: f.midY)
      await input.glide(ctx, from: NSPoint(x: f.midX, y: f.midY), to: start)
      input.button(.leftMouseDown, at: start)
      held.point = start
      try await ctx.waitUntil("the button shows as held", timeout: 2) { NSEvent.pressedMouseButtons & 1 != 0 }
      input.warp(NSPoint(x: f.minX, y: f.midY))
      held.point = NSPoint(x: f.minX, y: f.midY)
      await ctx.sleep(0.8)
      ctx.expect(!layout.showLeftPanel, "with the button held, the pointer at the screen's left edge, with no move there, leaves the sidebar hidden",
                 "pointer \(NSStringFromPoint(NSEvent.mouseLocation)), buttons \(NSEvent.pressedMouseButtons)")
      // Let go there: the pointer at rest at the edge brings it in.
      input.button(.leftMouseUp, at: NSPoint(x: f.minX, y: f.midY))
      held.point = nil
      let revealed = await ctx.poll(timeout: 1.5) { layout.showLeftPanel }
      ctx.expect(revealed, "the button let go at the screen's left edge, the resting pointer there reveals the sidebar",
                 "pointer \(NSStringFromPoint(NSEvent.mouseLocation)), buttons \(NSEvent.pressedMouseButtons)")
    }
  }
}

@MainActor private final class SeenMoves { var last: NSPoint?; var window = "nil"; var toMain = false }

/// Non-failing settle for cleanup and best-effort full-screen transitions. macOS moves the window and its Space itself,
/// after the style mask changes and with no layer of Dew's in motion: on the active Space, its frame and layers held for
/// 0.6 s.
@MainActor func settleWindowLayers(_ ctx: E2EContext, in window: NSWindow, timeout: TimeInterval = 3) async {
  var frame = NSRect.zero, still = 0
  _ = await ctx.poll(timeout: timeout, interval: 0.05) {
    let rest = window.isOnActiveSpace && window.frame == frame && (window.contentView.map { UISuites.layersAtRest(in: $0) } ?? true)
    still = rest ? still + 1 : 0
    frame = window.frame
    return still >= 12
  }
}

/// Where a test's held button is, to let it go there in cleanup.
@MainActor private final class HeldPoint { var point: NSPoint? }

/// The real cursor, through the window server: posted moves (Dew hears them) and warps (it hears nothing).
@MainActor private struct EdgeTestPointer {
  /// The main display's top, to turn screen points (bottom-left origin) into the window server's (top-left).
  let primaryTop: CGFloat
  func move(_ p: NSPoint) {
    E2ERealInput.post(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: p.x, y: primaryTop - p.y),
                              mouseButton: .left))
  }
  func warp(_ p: NSPoint) { E2ERealInput.warp(CGPoint(x: p.x, y: primaryTop - p.y)) }
  func button(_ type: CGEventType, at p: NSPoint) {
    E2ERealInput.post(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: p.x, y: primaryTop - p.y),
                              mouseButton: .left))
  }
  func glide(_ ctx: E2EContext, from: NSPoint, to: NSPoint, steps: Int = 24) async {
    for i in 1...steps {
      let k = CGFloat(i) / CGFloat(steps)
      move(NSPoint(x: from.x + (to.x - from.x) * k, y: from.y + (to.y - from.y) * k))
      await ctx.sleep(1.0 / 60)
    }
    await ctx.sleep(0.05)
  }
}

/// The action of a menu item an E2E adds: brings a window forward and makes it key, while the key equivalent that fired
/// it is handled (as AppKit's ⌘` window cycling does).
@MainActor final class E2EWindowBringer: NSObject {
  private weak var window: NSWindow?
  init(_ window: NSWindow) { self.window = window }
  @objc func bring(_ sender: Any?) { window?.makeKeyAndOrderFront(nil) }
}

/// The Dock on the main display, as the window server shows it: hidden while it auto-hides (its setting, or a full
/// screen's), shown otherwise.
@MainActor private enum E2EDock {
  static func shown() -> Bool {
    guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return false }
    let main = CGDisplayBounds(CGMainDisplayID())
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return windows.contains { info in
      guard (info[kCGWindowOwnerPID as String] as? pid_t) == dock.processIdentifier,
            (info[kCGWindowLayer as String] as? Int) == Int(CGWindowLevelForKey(.dockWindow)),
            let bounds = info[kCGWindowBounds as String] as? NSDictionary,
            let rect = CGRect(dictionaryRepresentation: bounds) else { return false }
      return rect.intersects(main)
    }
  }

  /// The Dock left hidden while its own setting says to show it: restarted, it comes back as that setting says.
  /// False when the setting hides it (nothing to put back).
  static func restartIfHiddenAgainstItsSetting() async -> Bool {
    guard CFPreferencesCopyAppValue("autohide" as CFString, "com.apple.dock" as CFString) as? Bool != true else { return false }
    let killall = Process()
    killall.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
    killall.arguments = ["Dock"]
    return await withCheckedContinuation { done in
      killall.terminationHandler = { _ in done.resume(returning: true) }
      do {
        try killall.run()
      } catch {
        killall.terminationHandler = nil
        done.resume(returning: false)
      }
    }
  }
}
