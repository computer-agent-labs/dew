#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// "Dew is here" on Dew's windows in Mission Control.
///
/// - In `ui`: the overlay forced on (`MissionControlOverlays.forced`, as the dev default does), on a browser window, two
///   browser windows and a mini-window, light and dark. It leaves focus, the first responder and the pages as they were.
/// - In the explicit `mission-control` suite: the real thing. It opens Mission Control (it takes the whole screen, so a
///   test Mac runs it exclusive) and screen-captures the thumbnails, which needs Screen Recording for the dev id.
/// Closes a Mission Control (or App Exposé, Show Desktop) left open, by an earlier run or a failed step: Esc first (the
/// toggle doesn't always close one Dew didn't open), then the Mission Control app's toggle. Logs what it did.
@MainActor func e2eCloseLeftoverMissionControl(_ ctx: E2EContext) async {
  let overlays = MissionControlOverlays.shared
  guard !overlays.diagnostics().contains("state=none") else { return }
  ctx.log("closing a Mission Control left open: \(overlays.diagnostics())")
  let middle = NSScreen.screens.first.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) } ?? .zero
  E2ERealInput.post(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: middle, mouseButton: .left))
  for down in [true, false] { E2ERealInput.post(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)) }
  _ = await ctx.poll(timeout: 1.2) { overlays.diagnostics().contains("state=none") }
  if !overlays.diagnostics().contains("state=none") {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    p.arguments = ["-a", "Mission Control"]
    try? p.run()
    p.waitUntilExit()
    _ = await ctx.poll(timeout: 1.5) { overlays.diagnostics().contains("state=none") }
  }
  ctx.log("after closing: \(overlays.diagnostics())")
}

extension UISuites {
  func addMissionControlOverlayTests(_ s: E2ESuite) {
    s.test("mission control overlay: forced on, a browser window says \"Dew is here\", two windows and a mini-window add their workspace; focus, first responder and pages stay; light and dark",
           timeout: 90, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let windows: BrowserWindows = app.services.windows
      let overlays = MissionControlOverlays.shared
      let previousAppearance = NSApp.appearance
      let previousScheme = app.preferences.colorScheme
      // Busy pages (a long article), so the captures show how the overlay reads over real content.
      let article = try ctx.fixture("/text/article.html")
      let t = try await ctx.workspace(d, "Research", tree: [("notes", []), ("popped", [])], urls: [article, article])
      await d.e2eSelectWorkspace(id: t.ws)
      await d.e2eSelectTab(id: t["notes"])
      let notes = try await ctx.readyBrowser(d, w, t["notes"], fixtureReady: false)
      try await ctx.waitForJS(notes, "performance.getEntriesByName('first-contentful-paint').length > 0", timeout: 10)
      try await self.windowAtRest(ctx, "the article painted", in: w)
      let research = try ctx.unwrap(app.currentWorkspace, "Research")
      research.title = "Research"
      research.icon = "🔭"
      var cleanups: [@MainActor () -> Void] = []
      ctx.onCleanup {
        overlays.forced = false
        NSApp.appearance = previousAppearance
        app.colorScheme = previousScheme
        cleanups.forEach { $0() }
      }

      /// Dew's Light or Dark look (the overlay takes the window's colors), on a Mac in the same appearance.
      @MainActor func setDark(_ dark: Bool, _ extra: [NSWindow] = []) async throws {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        app.colorScheme = dark ? .dark : .light
        try await self.waitAppearance(ctx, in: w, dark: dark, extra: extra)
      }

      // One window. The page's focus settles first (a control reading over the same wait, with no overlay).
      try await ctx.waitUntilSteady("the page's focus settled", interval: 0.1, consecutiveReads: 4) {
        w.firstResponder.map { ObjectIdentifier($0) }
      }
      let settled = w.firstResponder
      await ctx.sleep(0.3)  // the control: as long as the overlay's own reading below
      let responder = w.firstResponder
      @MainActor func describe(_ r: NSResponder?) -> String { r.map { "\(type(of: $0))" } ?? "nil" }
      ctx.log("first responder: \(describe(settled)), 0.3 s later \(describe(responder))")
      let wasKey = w.isKeyWindow
      let frame = w.frame
      // The page's own view (Chromium's), found in the window: required with the real engine, so the checks on it run.
      @MainActor func pageView(in view: NSView) -> NSView? {
        if NSStringFromClass(type(of: view)).contains("RenderWidgetHostViewCocoa") { return view }
        for sub in view.subviews { if let found = pageView(in: sub) { return found } }
        return nil
      }
      let page = w.contentView.flatMap(pageView(in:))
      if !ctx.runner.engineIsMock { _ = try ctx.unwrap(page, "the page's view in the window") }
      let pageFrame = page?.frame
      overlays.forced = true
      try await ctx.waitUntil("the overlay is on the window", timeout: 2) { overlays.overlay(on: w) != nil }
      let overlay = try ctx.unwrap(overlays.overlay(on: w), "overlay")
      ctx.expect(overlay.lines.workspaceTitle == nil, "one window: \"Dew is here\" only", "\(overlay.lines)")
      ctx.expect(overlay.cutLines.isEmpty, "\"Dew is here\" shows in full, no \"…\"", "cut: \(overlay.cutLines)")
      ctx.expect(overlay.hitTest(NSPoint(x: overlay.bounds.midX, y: overlay.bounds.midY)) == nil, "the pointer goes through it")
      ctx.expect(overlay.superview === w.contentView?.superview && overlay.frame == w.contentView?.frame, "it covers the window's content, over it")
      _ = await ctx.poll(timeout: 0.3) { w.firstResponder !== responder || w.isKeyWindow != wasKey || w.frame != frame }
      // From the top of the window down (its frame view, where the card is), the page's center is still the page: the
      // card and the blur over the content take no clicks.
      if let page, let frameView = w.contentView?.superview {
        let center = page.convert(NSPoint(x: page.bounds.midX, y: page.bounds.midY), to: nil)
        let hit = frameView.hitTest(center)
        ctx.expect(hit.map { $0 === page || $0.isDescendant(of: page) } ?? false,
                   "a click at the page's center reaches the page, not the overlay or its blur", hit.map { "\(type(of: $0))" } ?? "nil")
      }
      ctx.expect(w.firstResponder === responder, "the first responder is the same",
                 "before \(describe(responder)), with the overlay \(describe(w.firstResponder))")
      ctx.expect(w.isKeyWindow == wasKey, "key window as it was")
      ctx.expect(w.frame == frame, "the window isn't resized")
      if let page { ctx.expect(page.window === w && page.frame == pageFrame, "the page is the same, not resized", "\(String(describing: pageFrame)) → \(page.frame)") }
      try await setDark(false)
      ctx.capture(w, "mission-control-overlay-one-window-light")
      try await setDark(true)
      ctx.capture(w, "mission-control-overlay-one-window-dark")
      overlays.forced = false
      try await ctx.waitUntil("the overlay goes", timeout: 2) { overlays.overlay(on: w) == nil && !(w.contentView?.superview?.subviews.contains { $0 is MissionControlOverlayView } ?? false) }

      // Two windows and a mini-window: each adds its workspace.
      let writing = app.actions.createWorkspace(title: "Writing", icon: "✍️", goTo: false)
      // Gone after its window: left, its page is one more open page in every later test (setup finds it to place).
      ctx.onLateCleanup { await d.e2eDeleteWorkspace(id: writing.id.uuidString) }
      _ = app.actions.createTab(in: writing, url: article, switchToTab: false)
      let second = windows.openWindow(showing: writing, frame: NSRect(x: w.frame.minX + 80, y: w.frame.minY + 60, width: 1000, height: 680),
                                      makeKey: false)
      let w2 = try ctx.unwrap(second.window, "second window")
      ctx.env.registerOwnWindow(w2)
      cleanups.append { if !second.isClosed { w2.close() } }
      let popped = try ctx.unwrap(t["popped"], "page")
      await d.e2eOpenMiniWindow(tabID: popped)
      try await ctx.waitUntil("the mini-window is open", timeout: 3) { d.e2eMiniWindow(tabID: popped) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: popped), "mini-window")
      ctx.env.registerOwnWindow(mini)
      cleanups.append { app.services.miniWindows.close(tabID: UUID(uuidString: popped)!) }
      overlays.forced = true
      try await ctx.waitUntil("every window has the overlay", timeout: 2) {
        overlays.overlay(on: w) != nil && overlays.overlay(on: w2) != nil && overlays.overlay(on: mini) != nil
      }
      ctx.expect(overlays.overlay(on: w)?.lines.workspaceTitle == "Research", "the first window: its workspace", "\(String(describing: overlays.overlay(on: w)?.lines))")
      ctx.expect(overlays.overlay(on: w2)?.lines.workspaceTitle == "Writing", "the second window: its workspace")
      ctx.expect(overlays.overlay(on: mini)?.lines.workspaceTitle == "Research", "the mini-window: its page's workspace")
      for window in [w, w2, mini] { try await self.windowAtRest(ctx, "the overlays settled", in: window) }
      /// Every window's title and workspace line in full (`size`: which window sizes, for the log).
      @MainActor func expectWhole(_ size: String) {
        for (name, window) in [("first window", w), ("second window", w2), ("mini-window", mini)] {
          let cut = overlays.overlay(on: window)?.cutLines ?? ["no overlay"]
          ctx.expect(cut.isEmpty, "\(size), \(name): \"Dew is here\" and its workspace show in full", "cut: \(cut), window \(window.frame.size)")
        }
      }
      for dark in [false, true] {
        try await setDark(dark, [w2, mini])
        let look = dark ? "dark" : "light"
        expectWhole(look)
        ctx.capture(w, "mission-control-overlay-two-windows-first-\(look)")
        ctx.capture(w2, "mission-control-overlay-two-windows-second-\(look)")
        ctx.capture(mini, "mission-control-overlay-mini-window-\(look)")
      }

      // The smallest windows: a browser window and a mini-window at their minimum sizes, where the card is smallest.
      let frames = (w.frame, mini.frame)
      cleanups.append { w.setFrame(frames.0, display: false); mini.setFrame(frames.1, display: false) }
      for (window, minimum) in [(w, Metrics.windowMinSize), (mini, Metrics.miniWindowMin)] {
        let content = window.frameRect(forContentRect: NSRect(origin: .zero, size: minimum))
        window.setFrame(NSRect(origin: window.frame.origin, size: content.size), display: true)
      }
      for window in [w, mini] { try await self.windowAtRest(ctx, "at the smallest size", in: window) }
      ctx.log("smallest: window \(w.contentView?.frame.size ?? .zero), mini-window \(mini.contentView?.frame.size ?? .zero)")
      for dark in [false, true] {
        try await setDark(dark, [mini])
        let look = dark ? "dark" : "light"
        expectWhole("smallest, \(look)")
        ctx.capture(w, "mission-control-overlay-smallest-window-\(look)")
        ctx.capture(mini, "mission-control-overlay-smallest-mini-window-\(look)")
      }
      // A 2x run (`DEW_E2E_PIXEL_2X=1`): the same smallest windows on a Retina screen (`PixelScreen`).
      if PixelScreen.wantsTwoX {
        try await PixelScreen.moveToTwoX(w, ctx)
        try await PixelScreen.moveToTwoX(mini, ctx)
        for window in [w, mini] { try await self.windowAtRest(ctx, "on the 2x screen", in: window) }
        for dark in [false, true] {
          try await setDark(dark, [mini])
          let look = dark ? "dark" : "light"
          expectWhole("smallest at 2x, \(look)")
          ctx.capture(w, "mission-control-overlay-smallest-window-2x-\(look)")
          ctx.capture(mini, "mission-control-overlay-smallest-mini-window-2x-\(look)")
        }
      }

      // A workspace name too long for the card is the one line that's cut short.
      let longName = "Research notes for the spring launch, the pricing page and every interview we ran"
      research.title = longName
      overlays.forced = false
      overlays.forced = true
      try await ctx.waitUntil("the overlay shows the long name", timeout: 2) { overlays.overlay(on: mini)?.lines.workspaceTitle == longName }
      let cut = overlays.overlay(on: mini)?.cutLines ?? []
      ctx.expect(cut == ["workspace"], "a too-long workspace name is cut short; the title isn't", "cut: \(cut)")
      try await self.windowAtRest(ctx, "the old overlay faded out, the new one in", in: mini)
      ctx.capture(mini, "mission-control-overlay-smallest-mini-window-long-workspace")
      research.title = "Research"
      overlays.forced = false
      try await ctx.waitUntil("every overlay goes", timeout: 2) { !overlays.isShown }
    }
  }

  func addMissionControlTests(_ s: E2ESuite) {
    s.test("mission control: switched off, nothing; on, Dew's windows say \"Dew is here\" (two windows and a mini-window: with their workspace), gone when it closes; not in App Exposé or Show Desktop",
           timeout: 120, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let overlays = MissionControlOverlays.shared
      guard overlays.isAvailable else { throw E2EEnvBlocked(description: "SkyLight's notification is unavailable on this macOS") }
      guard !MissionControlGrouping.read() else { throw E2EEnvBlocked(description: "\"Group windows by application\" is on") }
      let previousAppearance = NSApp.appearance
      let previousScheme = app.preferences.colorScheme
      // The switch in Settings (off by default) on for the run, put back after.
      let wasOn = app.preferences.missionControlOverlay
      app.setBoolPreference(.missionControlOverlay, true)
      overlays.recordsEvents = true
      let mc = "/System/Applications/Mission Control.app/Contents/MacOS/Mission Control"
      var cleanups: [@MainActor () -> Void] = []
      ctx.onCleanup {
        await e2eCloseLeftoverMissionControl(ctx)
        app.setBoolPreference(.missionControlOverlay, wasOn)
        overlays.recordsEvents = false
        NSApp.appearance = previousAppearance
        app.colorScheme = previousScheme
        cleanups.forEach { $0() }
      }
      /// Since `mark` (an index into the events): once the overlay went, it didn't come back.
      @MainActor func expectNoShowAfterHide(_ name: String, since mark: Int) {
        let after = Array(overlays.events.dropFirst(mark))
        guard let hide = after.firstIndex(where: { $0.hasSuffix(" hide") }) else { return }
        let reshown = after[(hide + 1)...].contains { $0.hasSuffix(" show") }
        ctx.expect(!reshown, "\(name): once gone as it closes, the overlay doesn't come back", after.suffix(30).joined(separator: "\n"))
      }
      @MainActor func describe(_ r: NSResponder?) -> String { r.map { "\(type(of: $0))" } ?? "nil" }
      @MainActor func dumpEvents(_ name: String) {
        ctx.log("\(name) events:\n" + overlays.events.joined(separator: "\n"))
        overlays.recordsEvents = true   // clears
      }
      @MainActor func look(dark: Bool, _ extra: [NSWindow] = []) async throws {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        app.colorScheme = dark ? .dark : .light
        try await self.waitAppearance(ctx, in: w, dark: dark, extra: extra)
      }
      @MainActor func run(_ path: String, _ args: [String] = []) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        try? p.run()
        p.waitUntilExit()
      }
      /// The screen, cropped to Dew's own windows as the window server shows them (their thumbnails in Mission Control):
      /// nothing of the other apps on the screen.
      @MainActor func screenshot(_ name: String) {
        let ours = Set(NSApp.windows.filter { ($0 is MainWindow || $0 is MiniWindow) && $0.isVisible }.map(\.windowNumber))
        let rects = (CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? [])
          .compactMap(WindowServerWindow.init(info:)).filter { ours.contains($0.number) }.map(\.bounds)
        guard let first = rects.first else { ctx.log("no screenshot for \(name): no Dew window on screen"); return }
        let area = rects.dropFirst().reduce(first) { $0.union($1) }.insetBy(dx: -8, dy: -8)
        let path = NSTemporaryDirectory() + "dew-mc-\(UUID().uuidString).png"
        run("/usr/sbin/screencapture", ["-x", "-R", "\(Int(area.minX)),\(Int(area.minY)),\(Int(area.width)),\(Int(area.height))", path])
        if let data = FileManager.default.contents(atPath: path) { _ = ctx.attach(data, name: name + ".png") } else { ctx.log("no screenshot for \(name)") }
        try? FileManager.default.removeItem(atPath: path)
      }
      @MainActor func missionControl(_ name: String, expectWorkspace: [NSWindow: String] = [:]) async throws {
        let responder = w.firstResponder
        let wasKey = w.isKeyWindow
        let start = CACurrentMediaTime()
        run("/usr/bin/open", ["-a", "Mission Control"])
        do {
          try await ctx.waitUntil("\(name): the overlay shows", timeout: 2) { overlays.overlay(on: w) != nil }
        } catch {
          ctx.log("\(name): \(overlays.diagnostics())")
          dumpEvents(name)
          screenshot("mission-control-\(name)-no-overlay")
          run("/usr/bin/open", ["-a", "Mission Control"])
          throw error
        }
        ctx.log(String(format: "%@: shown %.0f ms after the open command", name, (CACurrentMediaTime() - start) * 1000))
        await ctx.sleep(0.8)  // Mission Control's own opening animation, for the screen shot
        screenshot("mission-control-\(name)")
        // The window's own surface, which is what its thumbnail shows (no Screen Recording needed: works in the VMs too).
        ctx.capture(w, "mission-control-\(name)-window-surface")
        for (window, title) in expectWorkspace {
          ctx.expect(overlays.overlay(on: window)?.lines.workspaceTitle == title, "\(name): \(title)'s window says so",
                     "\(String(describing: overlays.overlay(on: window)?.lines))")
        }
        if expectWorkspace.isEmpty { ctx.expect(overlays.overlay(on: w)?.lines.workspaceTitle == nil, "\(name): one window, no workspace line") }
        let seen = overlays.diagnostics()
        ctx.log("\(name): before closing: \(seen)")
        guard seen.contains("state=missionControl") else {
          ctx.expect(false, "\(name): Mission Control is still open before the close command", seen)
          dumpEvents(name)
          return
        }
        let closing = CACurrentMediaTime()
        let mark = overlays.events.count
        let keyBefore = NSApp.keyWindow.map { "\(type(of: $0))#\($0.windowNumber)" } ?? "none"
        run("/usr/bin/open", ["-a", "Mission Control"])
        try await ctx.waitUntil("\(name): the overlay goes as it closes", timeout: 2) { !overlays.isShown }
        ctx.log(String(format: "%@: hidden %.0f ms after the close command", name, (CACurrentMediaTime() - closing) * 1000))
        _ = await ctx.poll(timeout: 1.5) { overlays.isShown }
        ctx.expect(!overlays.isShown, "\(name): still gone once it has closed")
        expectNoShowAfterHide(name, since: mark)
        let keyAfter = NSApp.keyWindow.map { "\(type(of: $0))#\($0.windowNumber)" } ?? "none"
        ctx.expect(w.firstResponder === responder && w.isKeyWindow == wasKey, "\(name): focus as it was",
                   "key window \(keyBefore) → \(keyAfter) (main #\(w.windowNumber)); first responder \(describe(responder)) → \(describe(w.firstResponder)); active \(NSApp.isActive)")
        screenshot("mission-control-\(name)-closed")
        dumpEvents(name)
      }

      // A Mission Control (or App Exposé) left open by an earlier run is closed first, and again at the end.
      await e2eCloseLeftoverMissionControl(ctx)
      let article = try ctx.fixture("/text/article.html")   // a busy page: the screen captures show the blur
      let t = try await ctx.workspace(d, "Research", tree: [("notes", []), ("popped", [])], urls: [article, article])
      await d.e2eSelectWorkspace(id: t.ws)
      let research = try ctx.unwrap(app.currentWorkspace, "Research")
      research.title = "Research"
      research.icon = "🔭"
      // On macOS 27 Mission Control gives the front to Finder, and an activation still on its way when it opens (this
      // one) ends it at once: let it land first.
      try await ctx.env.ensureForeground(w)
      await ctx.sleep(1.5)  // macOS's activation lands (nothing in the app says when)

      // Switched off in Settings (the default): Mission Control opens with no overlay, and the window list isn't read.
      app.setBoolPreference(.missionControlOverlay, false)
      let checksWhileOff = overlays.checkCount
      run("/usr/bin/open", ["-a", "Mission Control"])
      try await ctx.waitUntil("switched off: Mission Control opens", timeout: 3) { overlays.diagnostics().contains("state=missionControl") }
      _ = await ctx.poll(timeout: 1.0) { overlays.isShown || overlays.checkCount != checksWhileOff }
      ctx.expect(!overlays.isShown, "switched off: no overlay", overlays.diagnostics())
      ctx.expect(overlays.checkCount == checksWhileOff, "switched off: the window list wasn't read",
                 "\(overlays.checkCount - checksWhileOff) checks")
      screenshot("mission-control-switched-off")
      run("/usr/bin/open", ["-a", "Mission Control"])
      try await ctx.waitUntil("switched off: Mission Control closes", timeout: 3) { overlays.diagnostics().contains("state=none") }
      app.setBoolPreference(.missionControlOverlay, true)
      try await ctx.env.ensureForeground(w)
      await ctx.sleep(1.5)  // macOS's activation lands (nothing in the app says when)

      try await look(dark: false)
      try await missionControl("one-window-light")
      try await look(dark: true)
      try await missionControl("one-window-dark")

      // Not App Exposé, not Show Desktop.
      @MainActor func notInAppExposeOrShowDesktop(_ tag: String) async {
        for (name, arg) in [("app-expose", "2"), ("show-desktop", "1")] {
          run(mc, [arg])
          _ = await ctx.poll(timeout: 1.2) { overlays.isShown }
          ctx.expect(!overlays.isShown, "\(tag)\(name): no overlay", overlays.diagnostics())
          ctx.log("\(tag)\(name): \(overlays.diagnostics())")
          screenshot("mission-control-not-\(tag)\(name)")
          run(mc, [arg])
          await ctx.sleep(1.2)  // macOS's own animation back out, before the next one
        }
      }
      await notInAppExposeOrShowDesktop("")

      // Two windows and a mini-window.
      let writing = app.actions.createWorkspace(title: "Writing", icon: "✍️", goTo: false)
      ctx.onLateCleanup { await d.e2eDeleteWorkspace(id: writing.id.uuidString) }
      _ = app.actions.createTab(in: writing, url: article, switchToTab: false)
      let second = app.services.windows.openWindow(showing: writing, frame: NSRect(x: w.frame.minX + 80, y: w.frame.minY + 60, width: 1000, height: 680),
                                                   makeKey: false)
      let w2 = try ctx.unwrap(second.window, "second window")
      ctx.env.registerOwnWindow(w2)
      cleanups.append { if !second.isClosed { w2.close() } }
      let popped = try ctx.unwrap(t["popped"], "page")
      await d.e2eOpenMiniWindow(tabID: popped)
      try await ctx.waitUntil("the mini-window is open", timeout: 3) { d.e2eMiniWindow(tabID: popped) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: popped), "mini-window")
      ctx.env.registerOwnWindow(mini)
      cleanups.append { app.services.miniWindows.close(tabID: UUID(uuidString: popped)!) }
      try await ctx.env.ensureForeground(w)
      await ctx.sleep(1.5)  // macOS's activation lands (nothing in the app says when)
      try await look(dark: false, [w2, mini])
      try await missionControl("windows-light", expectWorkspace: [w: "Research", w2: "Writing", mini: "Research"])
      try await look(dark: true, [w2, mini])
      try await missionControl("windows-dark", expectWorkspace: [w: "Research", w2: "Writing", mini: "Research"])

      // Mission Control lays its windows out again while it stays open (a window closes; the pointer opens the Spaces
      // bar): a Dew thumbnail that grows then isn't a close, so the overlay stays, or comes back within a second.
      @MainActor func open() -> Bool { overlays.diagnostics().contains("state=missionControl") }
      @MainActor func movePointer(to point: CGPoint) async {
        let from = NSEvent.mouseLocation
        let height = NSScreen.screens.first?.frame.height ?? 0
        let start = CGPoint(x: from.x, y: height - from.y)
        for i in 1...12 {
          let t = CGFloat(i) / 12
          let p = CGPoint(x: start.x + (point.x - start.x) * t, y: start.y + (point.y - start.y) * t)
          E2ERealInput.post(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left))
          await ctx.sleep(0.02)  // the pointer's pace
        }
      }
      overlays.recordsEvents = true
      run("/usr/bin/open", ["-a", "Mission Control"])
      try await ctx.waitUntil("relayout: the overlay shows", timeout: 2) { overlays.overlay(on: w) != nil }
      await ctx.sleep(0.8)  // Mission Control's own opening animation, for the screen shot
      screenshot("mission-control-relayout-before")
      w2.close()
      // Mission Control lays the other windows out again (its own animation): their overlays hide and come back.
      await ctx.sleep(1.5)
      ctx.expect(open(), "relayout: Mission Control is still open after a window closed", overlays.diagnostics())
      ctx.expect(overlays.overlay(on: w) != nil && overlays.overlay(on: mini) != nil,
                 "relayout: after a window closed, the others still say \"Dew is here\"", overlays.diagnostics())
      screenshot("mission-control-relayout-window-closed")
      let screen = NSScreen.screens.first?.frame ?? .zero
      await movePointer(to: CGPoint(x: screen.midX, y: 4))
      await ctx.sleep(1.5)  // Mission Control opens its Spaces bar (its own animation)
      ctx.expect(open(), "relayout: Mission Control is still open with the pointer on the Spaces bar", overlays.diagnostics())
      ctx.expect(overlays.overlay(on: w) != nil, "relayout: with the pointer on the Spaces bar, the overlay is there", overlays.diagnostics())
      ctx.log("relayout: Spaces bar: \(overlays.diagnostics())")
      screenshot("mission-control-relayout-spaces-bar")
      await movePointer(to: CGPoint(x: screen.midX, y: screen.midY))
      await ctx.sleep(1.0)  // Mission Control folds its Spaces bar away (its own animation)
      ctx.expect(overlays.overlay(on: w) != nil, "relayout: pointer back down, the overlay is there", overlays.diagnostics())
      dumpEvents("relayout")
      let relayoutMark = overlays.events.count
      if !overlays.diagnostics().contains("state=none") { run("/usr/bin/open", ["-a", "Mission Control"]) }
      try await ctx.waitUntil("relayout: the overlay goes as it closes", timeout: 2) { !overlays.isShown }
      try await ctx.waitUntil("relayout: Mission Control has closed", timeout: 3) { overlays.diagnostics().contains("state=none") }
      _ = await ctx.poll(timeout: 1.0) { overlays.isShown }
      expectNoShowAfterHide("relayout", since: relayoutMark)
      ctx.log("relayout: after closing: \(overlays.diagnostics())")

      // After a Mission Control the pointer opened the Spaces bar in (on 15 and 26 its window then sits at layer 0), App
      // Exposé and Show Desktop still aren't Mission Control.
      await notInAppExposeOrShowDesktop("after-spaces-bar-")
      ctx.log("window-list checks: \(overlays.checkCount)")
    }

    // Stage Manager: its strip and windows are WindowManager's too (macOS 13 and later); none of it may read as Mission
    // Control. It's turned on for the run and put back as it was.
    s.test("stage manager: on, no overlay outside Mission Control",
           timeout: 60, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let overlays = MissionControlOverlays.shared
      // On, so "no overlay" is the detection's doing, not the switch's (off by default).
      let wasOn = app.preferences.missionControlOverlay
      app.setBoolPreference(.missionControlOverlay, true)
      ctx.onCleanup { app.setBoolPreference(.missionControlOverlay, wasOn) }
      @MainActor func run(_ path: String, _ args: [String]) -> String {
        let p = Process()
        let out = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = out
        // Output only: `defaults read` of a missing key says so on stderr, which isn't its value.
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
        return String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      }
      @MainActor func windowManagerWindows() -> [String] {
        (CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []).compactMap(WindowServerWindow.init(info:))
          .filter { $0.owner == "WindowManager" && $0.layer > -1000 }
          .map { "L\($0.layer) \(Int($0.bounds.minX)),\(Int($0.bounds.minY)) \(Int($0.bounds.width))x\(Int($0.bounds.height))" }
      }
      let previous = run("/usr/bin/defaults", ["read", "com.apple.WindowManager", "GloballyEnabled"])
      ctx.onCleanup {
        if previous == "1" || previous == "0" {
          _ = run("/usr/bin/defaults", ["write", "com.apple.WindowManager", "GloballyEnabled", "-bool", previous == "1" ? "true" : "false"])
        } else {
          _ = run("/usr/bin/defaults", ["delete", "com.apple.WindowManager", "GloballyEnabled"])
        }
      }
      await e2eCloseLeftoverMissionControl(ctx)
      guard overlays.diagnostics().contains("state=none") else {
        throw E2EEnvBlocked(description: "a Mission Control left open didn't close: \(overlays.diagnostics())")
      }
      // The strip shows the other stages, so it needs another app's window: with Dew's window alone it has nothing to
      // show and no window of its own, and Stage Manager on looks like Stage Manager off. A Finder window on a folder of
      // the test's own is that other stage; Dew coming forward puts it in the strip.
      @MainActor func finderWindows() -> Int {
        (CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []).compactMap(WindowServerWindow.init(info:))
          .filter { $0.owner == "Finder" && $0.layer == 0 }.count
      }
      @MainActor func finderAXWindows() -> [AXUIElement] {
        guard AXIsProcessTrusted(),
              let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return [] }
        var windows: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(finder.processIdentifier), kAXWindowsAttribute as CFString,
                                            &windows) == .success else { return [] }
        return windows as? [AXUIElement] ?? []
      }
      // Only a window the reveal opened is closed. With Finder's "Open folders in tabs instead of new windows" the folder
      // comes up as a tab in a window that was already open, which then has its title: closing that window would close
      // the tabs beside it too. That tab is left; removing the folder is enough there.
      @MainActor func closeFinderWindow(titled title: String, openedSince before: [AXUIElement]) {
        for window in finderAXWindows() where !before.contains(where: { CFEqual($0, window) }) {
          var name: CFTypeRef?
          var close: CFTypeRef?
          guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &name) == .success, name as? String == title,
                AXUIElementCopyAttributeValue(window, kAXCloseButtonAttribute as CFString, &close) == .success, let close else { continue }
          AXUIElementPerformAction(close as! AXUIElement, kAXPressAction as CFString)
        }
      }
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dew-stage-\(UUID().uuidString.prefix(8))")
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let item = folder.appendingPathComponent("stage.txt")
      try Data("stage".utf8).write(to: item)
      let finderBefore = finderAXWindows()
      ctx.onCleanup {
        closeFinderWindow(titled: folder.lastPathComponent, openedSince: finderBefore)
        try? FileManager.default.removeItem(at: folder)
      }
      NSWorkspace.shared.activateFileViewerSelecting([item])
      // Finder may show it in a window it already had open: any Finder window is a stage of its own.
      try await ctx.waitUntil("a Finder window on the screen", timeout: 10) { finderWindows() > 0 }
      try await ctx.env.ensureForeground(w)
      let frameBefore = w.frame
      let windowsBefore = windowManagerWindows()
      _ = run("/usr/bin/defaults", ["write", "com.apple.WindowManager", "GloballyEnabled", "-bool", "true"])
      await ctx.sleep(2.5)  // Stage Manager lays the windows out (WindowManager's, not the app's)
      let windowsAfter = windowManagerWindows()
      ctx.log("Stage Manager was \(previous.isEmpty ? "unset" : previous); WindowManager windows before \(windowsBefore), after \(windowsAfter); window \(frameBefore) → \(w.frame)")
      // Its strip's windows (WindowManager's, just off the screen's left edge) show it took: else this proves nothing.
      guard windowsAfter != windowsBefore || w.frame != frameBefore else {
        throw E2EEnvBlocked(description: "Stage Manager didn't turn on (no WindowManager window or window frame changed)")
      }
      overlays.recordsEvents = true
      defer { overlays.recordsEvents = false }
      // Things that wake the watcher under Stage Manager: Dew comes forward, another app does, Dew again.
      var seen: Set<String> = []
      for step in 0..<3 {
        if step == 1 { _ = run("/usr/bin/open", ["-a", "Finder"]) } else { try? await ctx.env.ensureForeground(w) }
        var shown: String?
        _ = await ctx.poll(timeout: 1.5, interval: 0.1) {
          let d = overlays.diagnostics()
          if let r = d.range(of: "state=") { seen.insert(String(d[r.upperBound...].prefix { $0 != " " })) }
          if overlays.isShown { shown = d }
          return shown != nil
        }
        ctx.expect(shown == nil, "Stage Manager: no overlay outside Mission Control", shown ?? overlays.diagnostics())
      }
      ctx.log("Stage Manager: states seen \(seen.sorted()); events:\n" + overlays.events.joined(separator: "\n"))
      ctx.expect(seen == ["none"], "Stage Manager reads as nothing at all (not Mission Control, App Exposé or Show Desktop)", "\(seen)")
    }
  }
}
