import AppKit
import DewCore

/// Lag the perf study measured on a real profile (2026-10-26): a page switch waited 100 ms before showing the page,
/// 1 in 20 workspace tile clicks did nothing, and chrome animations / the split divider / live resize resized the page on
/// every frame. Run on a real profile (`scripts/run-e2e.sh "ui/lag*" --profile …`): its workspaces and pages are the
/// load; the fixture pages of the page-switch test are a control inside it.
extension UISuites {
  func addLagTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .foreground, .fixtures]

    s.test("lag: every click on a workspace tile goes to its workspace (40 clicks, like a person)", timeout: 300, requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let layout = app.layout
      if layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
      let (floating, shown) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel)
      if floating { layout.leftPanelFloatingEnabled = false }
      if !shown { layout.showLeftPanel = true }
      defer {
        if layout.showLeftPanel != shown { layout.showLeftPanel = shown }
        if layout.leftPanelFloatingEnabled != floating { layout.leftPanelFloatingEnabled = floating }
      }
      await ctx.sleep(0.5)
      // The profile's own workspaces with the most pages whose tiles are in view (a fresh profile: two new ones).
      var targets = app.library.regularVisibleWorkspaces
        .filter { !app.library.isShownInOtherWindow($0) && app.sidebar.dropFrames.visibleWorkspaceFrame($0.id) != nil }
        .sorted { $0.tabs.count > $1.tabs.count }.prefix(2).map(\.id.uuidString)
      if targets.count < 2 {
        targets = [try await ctx.workspace(d, "Tile A", tree: [("a", [])]).ws, try await ctx.workspace(d, "Tile B", tree: [("b", [])]).ws]
      }
      ctx.log("tile targets: \(targets.count), pages \(targets.map { id in app.library.workspaces.first { $0.id.uuidString == id }?.tabs.count ?? 0 })")

      final class Seen { var downs = 0; var ups = 0 }
      let seen = Seen()
      let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { event in
        nonisolated(unsafe) let event = event
        MainActor.assumeIsolated { if event.type == .leftMouseDown { seen.downs += 1 } else { seen.ups += 1 } }
        return event
      }
      defer { if let monitor { NSEvent.removeMonitor(monitor) } }

      var missed: [String] = [], times: [Double] = []
      for i in 0..<40 {
        let target = targets[i % 2]
        if d.e2eCurrentWorkspaceID() == target {
          await d.e2eSelectWorkspace(id: targets[(i + 1) % 2])
          await ctx.sleep(0.4)
        }
        let tile = try await ctx.visibleWorkspaceTile(d, w, target)
        let point = NSPoint(x: tile.midX, y: tile.midY)
        await E2EInput.hover(to: point, in: w)
        await ctx.sleep(0.15)
        let (downs, ups) = (seen.downs, seen.ups)
        let hit = w.contentView?.hitTest(point).map { String(describing: type(of: $0)) } ?? "nil"
        let tooltips = NSApp.windows.filter { $0.isVisible && String(describing: type(of: $0)).contains("ToolTip") }.count
        let start = E2EInput.now
        await E2EInput.click(at: point, in: w)
        let switched = await ctx.poll(timeout: 2, interval: 0.005) { d.e2eCurrentWorkspaceID() == target }
        if switched {
          times.append((E2EInput.now - start) * 1000)
        } else {
          missed.append("click \(i): downs +\(seen.downs - downs), ups +\(seen.ups - ups), hit \(hit), tooltips \(tooltips), dragging \(app.sidebar.isDragging), key \(w.isKeyWindow)")
        }
        await ctx.sleep(0.35)
      }
      let sorted = times.sorted()
      ctx.log(String(format: "click → workspace: median %.0f ms [%.0f–%.0f], n=%d", sorted.isEmpty ? -1 : sorted[sorted.count / 2], sorted.first ?? -1, sorted.last ?? -1, sorted.count))
      for m in missed { ctx.log(m) }
      ctx.expect(missed.isEmpty, "every tile click switched", "\(missed.count) of 40 missed")
    }

    // The 1-in-20 tile click the perf study saw: a page of the shown workspace asked for a site permission as it showed,
    // and the question's backdrop, over the whole window, took the click (it only answered the question).
    s.test("lag: a page's permission question doesn't take a click on a workspace tile; leaving the page answers it", timeout: 120,
           requires: shell.union([.realEngine])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      if app.layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
      let restore = LagLayout.dock(app)
      defer { restore() }
      let away = try await ctx.workspace(d, "Away", tree: [("a", [])])
      let asking = try await ctx.workspace(d, "Asking", tree: [("q", [])], urls: [try ctx.fixture("/theme/none.html")])
      try await ctx.clickRow(d, w, asking["q"])
      let b = try await ctx.readyBrowser(d, w, asking["q"], fixtureReady: false)
      @MainActor func asked() -> Bool { if case .permission = app.modals.current { return true } else { return false } }
      @MainActor func ask() async throws {
        _ = try await ctx.js(b, "(Notification.requestPermission(), true)", userGesture: true)
        try await ctx.waitUntil("the page's permission question shows", timeout: 5) { asked() }
        await ctx.sleep(0.3)
      }

      // A click beside the question, on the page: it answers the question, as before (nothing else happens).
      try await ask()
      let page = b.view.convert(b.view.bounds, to: nil)
      await E2EInput.click(at: NSPoint(x: page.maxX - 60, y: page.minY + 60), in: w)
      try await ctx.waitUntil("a click on the page answers the question", timeout: 3) { !asked() }
      ctx.expectEqual(d.e2eCurrentWorkspaceID(), asking.ws, "still on the page's workspace")

      // A click on another workspace's tile: it goes there, and the question of the page left behind is answered.
      try await ask()
      let tile = try await ctx.visibleWorkspaceTile(d, w, away.ws)
      await E2EInput.hover(to: NSPoint(x: tile.midX, y: tile.midY), in: w)
      await ctx.sleep(0.15)
      await E2EInput.click(at: NSPoint(x: tile.midX, y: tile.midY), in: w)
      let switched = await ctx.poll(timeout: 2, interval: 0.01) { d.e2eCurrentWorkspaceID() == away.ws }
      ctx.expect(switched, "the tile click goes to its workspace with the question up")
      ctx.expect(!asked() && app.modals.current == nil, "the question of the page left behind is gone")
      let state = try? await ctx.js(b, "Notification.permission")
      ctx.expectEqual(state?.string, "default", "it was answered 'not now' (not allowed, not blocked)")

      // The sidebar hidden (focus mode): it's still laid out, over the page's left part, but nothing goes through the
      // backdrop there: a click on that part of the page answers the question, as before.
      await d.e2eSelectWorkspace(id: asking.ws)
      try await ctx.waitUntil("the asking page shows again", timeout: 5) { ctx.isDisplayed(d, w, asking["q"]) }
      app.setFocusMode(true)
      ctx.onCleanup { if app.focus.focusMode { app.setFocusMode(false) } }
      await ctx.sleep(1.0)
      try await ask()
      let focused = b.view.convert(b.view.bounds, to: nil)
      // Inside where the sidebar would be at any width (210–350 pt).
      await E2EInput.click(at: NSPoint(x: max(focused.minX + 20, 100), y: focused.midY), in: w)
      try await ctx.waitUntil("with the sidebar hidden, a click where it would be answers the question", timeout: 3) { !asked() }
      ctx.expectEqual(d.e2eCurrentWorkspaceID(), asking.ws, "still on the page's workspace")
    }

    s.test("lag: a page switched to by click or j/k shows on the next turn, and rapid switching shows the last one", timeout: 180,
           requires: shell.union([.realEngine])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Switch", tree: [("p1", []), ("p2", []), ("p3", []), ("p4", []), ("p5", []), ("p6", [])])
      // Warm: every page has its browser (the switch is then only the wait the app adds).
      for id in t.order { try await ctx.clickRow(d, w, id); _ = try await ctx.readyBrowser(d, w, id, fixtureReady: false) }
      let probe = LagSwitchProbe(app: app, window: w)
      probe.start()
      defer { probe.stop() }
      for i in 0..<10 {
        try await ctx.clickRow(d, w, t.order[i % 2 == 0 ? 1 : 3])
        await ctx.sleep(0.35)
      }
      let clicks = probe.take()
      let next = try ctx.unwrap(app.commandSystem?.env.shortcuts.displayShortcut(for: .nextPage), "next-page shortcut")
      let previous = try ctx.unwrap(app.commandSystem?.env.shortcuts.displayShortcut(for: .previousPage), "previous-page shortcut")
      await E2EInput.press(.escape, in: w)
      await ctx.sleep(0.2)
      for i in 0..<10 {
        await LagInput.press(i % 2 == 0 ? next : previous, in: w)
        await ctx.sleep(0.35)
      }
      let keys = probe.take()
      ctx.log("click → page shown: \(LagStats.describe(clicks)); j/k → page shown: \(LagStats.describe(keys))")
      ctx.expect(clicks.count >= 8 && keys.count >= 8, "the switches were seen", "\(clicks.count) clicks, \(keys.count) keys")
      ctx.expect(LagStats.median(clicks) < 50, "a clicked page shows within 50 ms of the switch (no 100 ms wait)", LagStats.describe(clicks))
      ctx.expect(LagStats.median(keys) < 50, "a page switched to by j/k shows within 50 ms", LagStats.describe(keys))

      // Rapid: 8 presses 25 ms apart; the page shown at the end is the last one asked for, its own view attached.
      for _ in 0..<8 { await LagInput.press(next, in: w); await E2EInput.settle(0.025) }
      await ctx.sleep(0.5)
      let model = try ctx.unwrap(app.mainPaneTab, "main page")
      ctx.expect(app.displayedPrimaryTab === model, "after rapid j the displayed page is the model's")
      let view = app.runtime.browser(for: model)?.view
      ctx.expect(view?.window === w && view?.isHiddenOrHasHiddenAncestor == false, "its own page view is the one attached")
    }

    s.test("lag: the sidebar and focus mode move the page's clip and resize the page once, covering its card on every frame", timeout: 180,
           requires: shell.union([.realEngine, .inProcessGPU])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      if app.layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
      let restore = LagLayout.dock(app)
      defer { restore() }
      let content = try ctx.unwrap(w.contentView, "content view")
      let sidebarEdge = app.sidebar.frameInWindow?.maxX ?? 320
      // The band the card's left edge sweeps while the sidebar hides and shows, as the window server shows it: the frames
      // in which the red page's share of it changed are the card's steps on screen (the sidebar sliding there isn't red).
      // Logged: how many the window server shows depends on the machine's load.
      let band = NSRect(x: 0, y: content.bounds.midY - 20, width: sidebarEdge + 30, height: 40)
      @MainActor func onScreenSteps(_ act: () async -> Void) async -> Int {
        guard let sampler = E2EScreenSampler(window: w, rect: band) else { await act(); return -1 }
        await ctx.sleep(0.1)
        await act()
        await ctx.sleep(0.6)
        let red = sampler.stop().map { $0.r - max($0.g, $0.b) }
        return zip(red, red.dropFirst()).filter { abs($0.1 - $0.0) >= 2 }.count
      }

      let page = try await LagPage.red(ctx, d, w, "Clip")
      let container = try ctx.unwrap(page.superview, "page container")
      let focus = app.commandSystem?.env.shortcuts.shortcuts(for: .focusMode).first
      let actions: [(String, () async -> Void)] = [
        ("⌘← hides the sidebar", { await E2EInput.press(.leftArrow, modifiers: .command, in: w) }),
        ("⌘← shows it again", { await E2EInput.press(.leftArrow, modifiers: .command, in: w) }),
        ("focus mode on", { if let focus { await LagInput.press(focus, in: w) } }),
        ("⌘Esc leaves focus mode", { await E2EInput.press(.escape, modifiers: .command, in: w) }),
      ]
      for (index, (label, act)) in actions.enumerated() {
        let card = container.convert(container.bounds, to: nil)
        // A strip 40 pt inside the card's right edge, mid-height: the part a page resized late leaves blank.
        let strip = NSRect(x: card.maxX - 48, y: card.midY - 20, width: 8, height: 40)
        let sampler = E2EScreenSampler(window: w, rect: strip)
        let probe = PageFrameProbe(page: page)
        probe.start()
        var steps = -1
        if index < 2 { steps = await onScreenSteps(act) } else { await act() }
        await ctx.sleep(0.9)
        probe.stop()
        let samples = sampler?.stop() ?? []
        let notRed = samples.filter { $0.r - max($0.g, $0.b) <= 60 }
        ctx.log("\(label): \(probe.samples) passes, card moved in \(probe.cardSteps), on screen \(steps) steps, page resized \(probe.resizes)×, largest uncovered strip \(String(format: "%.1f", probe.worstGap)) pt, \(samples.count) screen samples, \(notRed.count) not the page's red")
        ctx.expect(probe.samples > 10, "\(label): sampled through the animation", "\(probe.samples)")
        // Steps on screen depend on the machine's load (logged); the page's resizes against the card's steps don't.
        // How many frames the card gets depends on the machine's load (logged; on a busy Mac even a page-less card can
        // land in one or two): judged against them, the page's resizes. In two frames, a spring's overshoot sampled past
        // the end takes a second resize to stay covered: judged from three.
        if index < 2 {
          if probe.cardSteps >= 3 {
            ctx.expect(probe.resizes < probe.cardSteps, "\(label): the page is resized less often than its card moves", "\(probe.resizes)× in \(probe.cardSteps) steps")
          }
        }
        // Once per layout change (focus mode hides the sidebar and the top bar) and once to fit, not on every frame.
        ctx.expect(probe.resizes <= (index < 2 ? 2 : 3), "\(label): the page is resized a few times, not on every frame", "\(probe.resizes)×")
        ctx.expect(probe.worstGap <= 0.5, "\(label): the page covers its card on every frame", String(format: "%.1f pt", probe.worstGap))
        if !samples.isEmpty {
          ctx.expect(notRed.isEmpty, "\(label): on screen, the card's right part shows the page on every frame", notRed.prefix(3).map(\.description).joined(separator: ", "))
        }
        ctx.expect(LagPage.fits(page), "\(label): settled, the page is its card's size", LagPage.describe(page))
      }
    }

    s.test("lag: the split divider follows the pointer: the pages are resized with each drag step and stop with the pointer", timeout: 180,
           requires: shell.union([.realEngine])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Divider", tree: [("m", []), ("s", [])])
      try await ctx.clickRow(d, w, t["m"])
      let main = try await ctx.readyBrowser(d, w, t["m"], fixtureReady: false)
      let sideTab = try ctx.unwrap(app.library.workspaces.flatMap(\.tabs).first { $0.id.uuidString == t["s"] }, "side page")
      app.actions.toggleTabInSideView(sideTab)
      if !app.rightPanel.showing { app.effects.setSplitScreen(open: true) }
      try await ctx.waitUntil("the side page shows", timeout: 10) {
        app.displayedSecondaryTab === sideTab && app.runtime.browser(for: sideTab)?.view.window === w
      }
      await ctx.sleep(0.8)
      let side = try ctx.unwrap(app.runtime.browser(for: sideTab)?.view, "side page view")
      let mainProbe = PageFrameProbe(page: main.view), sideProbe = PageFrameProbe(page: side)
      for direction in [1.0, -1.0] {
        let mainCard = try ctx.unwrap(main.view.superview, "main card").convert(main.view.superview!.bounds, to: nil)
        let sideCard = try ctx.unwrap(side.superview, "side card").convert(side.superview!.bounds, to: nil)
        let handle = NSPoint(x: (mainCard.maxX + sideCard.minX) / 2, y: sideCard.midY)
        let widthBefore = app.rightPanel.width
        mainProbe.start(); sideProbe.start()
        let steps = await E2EInput.drag(from: handle, to: NSPoint(x: handle.x - 80 * direction, y: handle.y), in: w, duration: 0.35,
                                        holdBeforeMove: 0.05, holdAtEnd: 0.02)
        let released = ProcessInfo.processInfo.systemUptime
        await ctx.sleep(0.8)
        mainProbe.stop(); sideProbe.stop()
        let lastChange = max(mainProbe.lastChange, sideProbe.lastChange)
        let tail = (lastChange - released) * 1000
        ctx.log(String(format: "drag %@: %d steps, width %.0f → %.0f, main resized %d×, side %d×, last resize %.0f ms after release, uncovered strip %.1f / %.1f pt, larger than the card in %d / %d passes",
                       direction > 0 ? "left" : "right", steps, widthBefore, app.rightPanel.width, mainProbe.resizes, sideProbe.resizes, tail,
                       mainProbe.worstGap, sideProbe.worstGap, mainProbe.overhangs, sideProbe.overhangs))
        ctx.expect(abs(app.rightPanel.width - widthBefore) > 40, "the drag resized the split", String(format: "%.0f → %.0f", widthBefore, app.rightPanel.width))
        ctx.expect(tail < 60, "the pages stop changing with the pointer (no spring after the last step)", String(format: "%.0f ms", tail))
        ctx.expect(mainProbe.worstGap <= 0.5 && sideProbe.worstGap <= 0.5, "both pages cover their cards on every frame")
        ctx.expect(mainProbe.overhangs == 0 && sideProbe.overhangs == 0, "both pages are their cards' size at every step (nothing animates: no page held larger)",
                   "\(mainProbe.overhangs) / \(sideProbe.overhangs) passes")
        ctx.expect(LagPage.fits(main.view) && LagPage.fits(side), "settled, both pages are their cards' size", "\(LagPage.describe(main.view)); \(LagPage.describe(side))")
        mainProbe.reset(); sideProbe.reset()
      }
      app.effects.setSplitScreen(open: false)
    }

    s.test("lag: a live resize of the window keeps the page over its card, resizes it a few times, and fits it at the end", timeout: 180,
           requires: shell.union([.realEngine])) { ctx in
      let (d, w) = try await ctx.shell()
      let page = try await LagPage.red(ctx, d, w, "Resize")
      let frame = w.frame
      defer { w.setFrame(frame, display: true) }
      for (label, dx, dy) in [("narrower", -300.0, 120.0), ("wider", 300.0, -120.0)] {
        let probe = PageFrameProbe(page: page)
        probe.start()
        let live = await LagInput.dragCorner(of: w, dx: dx, dy: dy)
        await ctx.sleep(0.6)
        probe.stop()
        ctx.log("\(label): live resize \(live ? "ran" : "didn't start"), \(probe.samples) passes, card resized in \(probe.cardSteps), page resized \(probe.resizes)×, largest uncovered strip \(String(format: "%.1f", probe.worstGap)) pt")
        ctx.expect(live, "\(label): the corner drag resized the window live")
        // How many steps the window takes depends on the machine's load (logged; a busy Mac can manage 3 in the drag, each
        // past the pause after which the page fits): judged against them, the page's resizes.
        ctx.expect(probe.cardSteps >= 1, "\(label): the window resized", "\(probe.cardSteps) steps")
        if probe.cardSteps >= 6 {
          ctx.expect(probe.resizes < probe.cardSteps, "\(label): the page is resized less often than the window steps", "\(probe.resizes)× in \(probe.cardSteps) steps")
        }
        ctx.expect(probe.worstGap <= 0.5, "\(label): the page covers its card throughout", String(format: "%.1f pt", probe.worstGap))
        ctx.expect(LagPage.fits(page), "\(label): settled, the page is its card's size", LagPage.describe(page))
      }

      // Back and forth by 260 pt, three times, quickly: past the 240 pt the page holds when the window shrinks, and back
      // past its 120 pt reserve, so both the shrink and the outgrow paths run; it isn't resized more than every 0.1 s
      // unless the window outgrows it.
      let probe = PageFrameProbe(page: page)
      probe.start()
      let back = CGVector(dx: -300, dy: 0), forth = CGVector(dx: -40, dy: 0)
      let live = await LagInput.dragCorner(of: w, through: [back, forth, back, forth, back, .zero], stepsPerLeg: 9)
      await ctx.sleep(0.8)
      probe.stop()
      ctx.log("back and forth: live resize \(live ? "ran" : "didn't start"), card resized in \(probe.cardSteps), page resized \(probe.resizes)×, largest uncovered strip \(String(format: "%.1f", probe.worstGap)) pt")
      ctx.expect(live, "back and forth: the corner drag resized the window live")
      if probe.cardSteps >= 6 {
        ctx.expect(probe.resizes * 3 <= probe.cardSteps, "back and forth: the page is resized at most every third step", "\(probe.resizes)× in \(probe.cardSteps) steps")
      }
      ctx.expect(probe.worstGap <= 0.5, "back and forth: the page covers its card throughout", String(format: "%.1f pt", probe.worstGap))
      ctx.expect(LagPage.fits(page), "back and forth: settled, the page is its card's size", LagPage.describe(page))
    }
  }
}

// MARK: Probes

/// Each run-loop pass (before waiting): the page view's size, and how much of its container it leaves uncovered on the
/// right / bottom (a blank strip).
@MainActor final class PageFrameProbe {
  let page: NSView
  private(set) var samples = 0
  private(set) var resizes = 0
  private(set) var worstGap: CGFloat = 0
  private(set) var lastChange: TimeInterval = 0
  /// Passes in which the page's card (its container) had moved or changed size: the animation's visible steps.
  private(set) var cardSteps = 0
  /// Passes in which the page stuck out past its card's right or bottom edge (clipped: hidden, not blank).
  private(set) var overhangs = 0
  private var lastSize: CGSize?
  private var lastCard: CGRect?
  private var observer: CFRunLoopObserver?

  init(page: NSView) { self.page = page }

  func start() {
    lastSize = page.frame.size
    lastCard = page.superview.map { $0.convert($0.bounds, to: nil) }
    let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.sample() }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    self.observer = observer
  }

  func stop() {
    if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
    observer = nil
  }

  func reset() { samples = 0; resizes = 0; worstGap = 0; lastChange = 0; cardSteps = 0; overhangs = 0 }

  private func sample() {
    guard let container = page.superview else { return }
    samples += 1
    let size = page.frame.size
    if let lastSize, lastSize != size { resizes += 1; lastChange = ProcessInfo.processInfo.systemUptime }
    lastSize = size
    let card = container.convert(container.bounds, to: nil)
    if let lastCard, lastCard != card { cardSteps += 1 }
    lastCard = card
    worstGap = max(worstGap, container.bounds.width - page.frame.maxX, container.bounds.height - page.frame.maxY)
    if page.frame.maxX > container.bounds.width + 1 || page.frame.maxY > container.bounds.height + 1 { overhangs += 1 }
  }
}

/// When a switched-to page shows: from the pass the model's main page changed to the pass its view is attached in `window`.
@MainActor final class LagSwitchProbe {
  let app: AppState
  let window: NSWindow
  private var observer: CFRunLoopObserver?
  private var pending: (tab: BrowserTab, at: TimeInterval)?
  private var lastModel: BrowserTab?
  private var times: [Double] = []

  init(app: AppState, window: NSWindow) { self.app = app; self.window = window }

  func start() {
    lastModel = app.mainPaneTab
    // After the pass's commit (order 2,000,001): what that frame shows.
    let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue, true, 2_000_001) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.sample() }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    self.observer = observer
  }

  func stop() {
    if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
    observer = nil
  }

  /// The switch-to-shown times so far (ms), cleared.
  func take() -> [Double] { defer { times = [] }; return times }

  private func sample() {
    let now = ProcessInfo.processInfo.systemUptime
    let model = app.mainPaneTab
    if model !== lastModel, let model { pending = (model, now); lastModel = model }
    guard let p = pending, p.tab === app.mainPaneTab, app.displayedPrimaryTab === p.tab,
          let view = app.runtime.browser(for: p.tab)?.view, view.window === window, !view.isHiddenOrHasHiddenAncestor else { return }
    times.append((now - p.at) * 1000)
    pending = nil
  }
}

enum LagStats {
  static func median(_ v: [Double]) -> Double { v.isEmpty ? .infinity : v.sorted()[v.count / 2] }
  static func describe(_ v: [Double]) -> String {
    guard let lo = v.min(), let hi = v.max() else { return "n=0" }
    return String(format: "median %.0f ms [%.0f–%.0f], n=%d", median(v), lo, hi, v.count)
  }
}

@MainActor enum LagInput {
  /// A configured shortcut, pressed with its modifiers.
  static func press(_ shortcut: Shortcut, in w: NSWindow) async {
    var mods: NSEvent.ModifierFlags = []
    if shortcut.modifiers.contains(.command) { mods.insert(.command) }
    if shortcut.modifiers.contains(.shift) { mods.insert(.shift) }
    if shortcut.modifiers.contains(.option) { mods.insert(.option) }
    if shortcut.modifiers.contains(.control) { mods.insert(.control) }
    let special: [ShortcutKey: E2EInput.Key] = [.upArrow: .upArrow, .downArrow: .downArrow, .leftArrow: .leftArrow,
                                                .rightArrow: .rightArrow, .escape: .escape, .space: .space, .return: .returnKey]
    if let key = special[shortcut.key] ?? E2EInput.Key.character(shortcut.key.character) { await E2EInput.press(key, modifiers: mods, in: w) }
  }
}

extension LagInput {
  /// Drags the window's bottom-right corner by (dx, dy) screen points over 0.3 s (36 posted drag events on a path fixed
  /// on the screen, as a hand moves). Returns whether AppKit ran a live resize for it.
  static func dragCorner(of w: NSWindow, dx: CGFloat, dy: CGFloat) async -> Bool {
    await dragCorner(of: w, through: [CGVector(dx: dx, dy: dy)], stepsPerLeg: 36, eased: true)
  }

  /// The corner dragged through these offsets from where it starts (screen points), `stepsPerLeg` posted drag events
  /// 1/120 s apart per leg.
  static func dragCorner(of w: NSWindow, through offsets: [CGVector], stepsPerLeg: Int, eased: Bool = false) async -> Bool {
    var started = false
    let observer = NotificationCenter.default.addObserver(forName: NSWindow.willStartLiveResizeNotification, object: w, queue: .main) { _ in
      MainActor.assumeIsolated { started = true }
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    let start = NSPoint(x: w.frame.maxX - 2, y: w.frame.minY + 2)
    if let e = E2EInput.mouseEvent(.leftMouseDown, at: w.convertPoint(fromScreen: start), in: w) { E2EInput.dispatch(e) }
    var from = CGVector.zero
    for to in offsets {
      for f in 1...stepsPerLeg {
        var t = Double(f) / Double(stepsPerLeg)
        if eased { t = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2 }
        let p = NSPoint(x: start.x + from.dx + (to.dx - from.dx) * t, y: start.y + from.dy + (to.dy - from.dy) * t)
        if let e = E2EInput.mouseEvent(.leftMouseDragged, at: w.convertPoint(fromScreen: p), in: w) { E2EInput.dispatch(e) }
        await E2EInput.settle(1.0 / 120)
      }
      from = to
    }
    let end = NSPoint(x: start.x + from.dx, y: start.y + from.dy)
    if let e = E2EInput.mouseEvent(.leftMouseUp, at: w.convertPoint(fromScreen: end), in: w, pressure: 0) { E2EInput.dispatch(e) }
    await E2EInput.settle(0.05)
    return started
  }
}

@MainActor enum LagLayout {
  /// The sidebar docked and shown (as the tests expect); returns how to put it back.
  static func dock(_ app: AppState) -> @MainActor () -> Void {
    let layout = app.layout
    let (floating, shown, focus) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel, app.focus.focusMode)
    if focus { app.setFocusMode(false) }
    if floating { layout.leftPanelFloatingEnabled = false }
    if !shown { layout.showLeftPanel = true }
    return {
      if app.focus.focusMode != focus { app.setFocusMode(focus) }
      if layout.showLeftPanel != shown { layout.showLeftPanel = shown }
      if layout.leftPanelFloatingEnabled != floating { layout.leftPanelFloatingEnabled = floating }
    }
  }
}

@MainActor enum LagPage {
  /// A fixture page painted red in a new workspace, shown in the main pane: its view.
  static func red(_ ctx: E2EContext, _ d: any E2EShellDriving, _ w: NSWindow, _ title: String) async throws -> NSView {
    let t = try await ctx.workspace(d, title, tree: [("r", [])], urls: [try ctx.fixture("/theme/none.html")])
    let id = t["r"]
    try await ctx.clickRow(d, w, id)
    let b = try await ctx.readyBrowser(d, w, id, fixtureReady: false)
    _ = try await ctx.waitForJS(b, "document.readyState === 'complete' && !!document.body", timeout: 10)
    _ = try await ctx.js(b, "(document.body.innerHTML = '', document.documentElement.style.background = document.body.style.background = 'rgb(220, 0, 0)', true)")
    await ctx.sleep(0.5)
    return b.view
  }

  /// The page ends at its container's right and bottom edges (it may start past the top / left: under a floating bar).
  static func fits(_ page: NSView) -> Bool {
    guard let c = page.superview else { return false }
    return abs(c.bounds.width - page.frame.maxX) < 0.5 && abs(c.bounds.height - page.frame.maxY) < 0.5
  }

  static func describe(_ page: NSView) -> String {
    guard let c = page.superview else { return "not in a container" }
    return String(format: "page %.1f×%.1f at %.1f,%.1f in %.1f×%.1f", page.frame.width, page.frame.height, page.frame.minX, page.frame.minY,
                  c.bounds.width, c.bounds.height)
  }
}
