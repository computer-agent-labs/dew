#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

private final class Seen { var downs = 0; var ups = 0 }

private enum Expected {
  case rgb([Double])
  /// The root's color as the page itself draws it in sRGB, read back from a 1 px canvas.
  case drawn
  /// The default canvas for the root's used color-scheme: the CSS system color Canvas as the page resolves it.
  case defaultCanvas
}

/// Lag the perf study measured on a large profile (2026-10-26): a page switch waited 100 ms before showing the page,
/// 1 in 20 workspace tile clicks did nothing, and chrome animations / the split divider / live resize resized the page on
/// every frame. Run on a real profile (`scripts/run-e2e.sh "ui/lag*" --profile …`): its workspaces and pages are the
/// load; the fixture pages of the page-switch test are a control inside it.
extension UISuites {
  func addLagTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .fixtures]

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
      // The profile's own workspaces with the most pages whose tiles are in view in the workspace row (a fresh profile:
      // two new ones).
      _ = try await ctx.workspaceRowTile(d, w, try ctx.unwrap(d.e2eCurrentWorkspaceID(), "the current workspace"), app: app)
      var targets = app.library.regularVisibleWorkspaces
        .filter { !app.library.isShownInOtherWindow($0) && app.e2eDropFrames(in: w).visibleWorkspaceFrame($0.id) != nil }
        .sorted { $0.tabs.count > $1.tabs.count }.prefix(2).map(\.id.uuidString)
      if targets.count < 2 {
        targets = [try await ctx.workspace(d, "Tile A", tree: [("a", [])]).ws, try await ctx.workspace(d, "Tile B", tree: [("b", [])]).ws]
      }
      ctx.log("tile targets: \(targets.count), pages \(targets.map { id in app.library.workspaces.first { $0.id.uuidString == id }?.tabs.count ?? 0 })")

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
        // The row opened by its title, as a person opens it, then the tile: each click closes the row.
        let tile = try await ctx.workspaceRowTile(d, w, target, app: app)
        let point = NSPoint(x: tile.midX, y: tile.midY)
        await E2EInput.hover(to: point, in: w)
        await ctx.sleep(0.15)
        let (downs, ups) = (seen.downs, seen.ups)
        let hit = w.contentView?.hitTest(point).map { String(describing: type(of: $0)) } ?? "nil"
        let tooltips = NSApp.windows.filter { $0.isVisible && $0 is ToolTipWindow }.count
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
    // and the question's backdrop, over the whole window, took the click (it only answered the question). A page's
    // question covers only its page (`PageCards`): it stays with the page, unanswered, and shows again with it.
    s.test("lag: a page's permission question doesn't take a click on a workspace tile; it stays with its page", timeout: 120,
           requires: shell.union([.foreground, .realEngine])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      if app.layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
      let restore = LagLayout.dock(app)
      defer { restore() }
      let away = try await ctx.workspace(d, "Away", tree: [("a", [])])
      let asking = try await ctx.workspace(d, "Asking", tree: [("q", []), ("r", [])], urls: [try ctx.fixture("/theme/none.html")])
      try await ctx.clickRow(d, w, asking["q"])
      let b = try await ctx.readyBrowser(d, w, asking["q"], fixtureReady: false)
      let asker = try ctx.unwrap(UUID(uuidString: asking["q"]), "the asking page")
      @MainActor func asked() -> Bool {
        if case .permission = PageCards.existingPresenter(for: asker)?.current { return true } else { return false }
      }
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

      // A click on another workspace's tile: it goes there; the question stays with the page left behind, unanswered.
      try await ask()
      let tile = try await ctx.workspaceRowTile(d, w, away.ws, app: app)
      await E2EInput.hover(to: NSPoint(x: tile.midX, y: tile.midY), in: w)
      await ctx.sleep(0.15)
      await E2EInput.click(at: NSPoint(x: tile.midX, y: tile.midY), in: w)
      let switched = await ctx.poll(timeout: 2, interval: 0.01) { d.e2eCurrentWorkspaceID() == away.ws }
      ctx.expect(switched, "the tile click goes to its workspace with the question up")
      ctx.expect(asked() && !app.cards.anyShownInWindow, "the question stays with the page left behind, not over this one")
      let state = try? await ctx.js(b, "Notification.permission")
      ctx.expectEqual(state?.string, "default", "it isn't answered (not allowed, not blocked)")

      // Back on its page, the question is up again over it. A click on another page's row in the shown sidebar (outside
      // the page's card): the row takes it, its page shows as on any row click, and the question stays with its page.
      await d.e2eSelectWorkspace(id: asking.ws)
      try await ctx.waitUntil("the asking page shows again", timeout: 5) { ctx.isDisplayed(d, w, asking["q"]) }
      ctx.expect(asked() && app.cards.anyShownInWindow, "the question is back over its page")
      try await ctx.clickRow(d, w, asking["r"])
      let rowSwitched = await ctx.poll(timeout: 3, interval: 0.01) { ctx.isDisplayed(d, w, asking["r"]) }
      ctx.expect(rowSwitched, "the row click goes to its page with the question up")
      ctx.expect(asked() && !app.cards.anyShownInWindow, "the question stays with its page (row click)")
      ctx.expectEqual(d.e2eCurrentWorkspaceID(), asking.ws, "still on the page's workspace (row click)")

      // The sidebar hidden (focus mode): it's still laid out, over the page's left part, but nothing goes through the
      // backdrop there: a click on that part of the page answers the question, as before. Asked from the fixtures' other
      // origin: the three questions above were each answered "not now", and after three Chrome stops the site asking
      // (its embargo), so a fourth from this origin would never show.
      try await ctx.clickRow(d, w, asking["q"])
      try await ctx.waitUntil("the asking page shows again (focus mode)", timeout: 5) { ctx.isDisplayed(d, w, asking["q"]) }
      let fixtures = try ctx.unwrap(ctx.fixtures, "fixture server")
      let other = try ctx.unwrap(fixtures.altOrigin.map { _ in fixtures.url("/theme/none.html", alt: true) }, "the fixtures' other origin")
      b.load(other)
      _ = try await ctx.waitForJS(b, "location.port === '\(other.port ?? 0)' && document.readyState === 'complete'", timeout: 15)
      app.setFocusMode(true)
      ctx.onCleanup { if app.focus.focusMode { app.setFocusMode(false) } }
      await ctx.sleep(1.0)
      try await ask()
      let focused = b.view.convert(b.view.bounds, to: nil)
      // Inside where the sidebar would be at any width (180–350 pt).
      await E2EInput.click(at: NSPoint(x: max(focused.minX + 20, 100), y: focused.midY), in: w)
      try await ctx.waitUntil("with the sidebar hidden, a click where it would be answers the question", timeout: 3) { !asked() }
      ctx.expectEqual(d.e2eCurrentWorkspaceID(), asking.ws, "still on the page's workspace")
    }

    s.test("lag: a page switched to by click or j/k shows on the next turn, and rapid switching shows the last one",
           timeout: 180, requires: shell.union([.foreground, .realEngine])) { ctx in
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

    // On screen as ScreenCaptureKit's window stream has it, the frames the window server shows (with the page's own pixels,
    // in its GPU process): a window image has the window as of its last commit, and the AppKit app moves the sidebar and
    // the card on Core Animation from one commit.
    s.test("lag: the sidebar and focus mode move the page's clip and resize the page once, covering its card on every frame", timeout: 180,
           requires: shell.union([.foreground, .realEngine, .captures])) { ctx in
      guard E2EWindowStream.isAvailable else { try ctx.skip("no Screen Recording permission (the window stream needs it)") }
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
      func onScreenSteps(_ band: [E2EScreenSampler.Sample]) -> Int {
        let red = band.map { $0.r - max($0.g, $0.b) }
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
        let stream = try await E2EWindowStream.start(w, maxFrames: 180)
        // Stopped however the test ends (a failed step mustn't leave it recording into later tests).
        ctx.onCleanup { _ = await stream.stop() }
        try await ctx.waitUntil("\(label): the window stream's first frame", timeout: 3) { stream.frameCount > 0 }
        let probe = PageFrameProbe(page: page)
        probe.start()
        await ctx.sleep(0.1)
        let t0 = ProcessInfo.processInfo.systemUptime
        await act()
        await ctx.sleep(0.9)
        probe.stop()
        // The band and the strip in each frame shown (frames ScreenCaptureKit scaled down to fit are left out).
        let shown = await stream.stop().filter { $0.contentScale == 1 }
        let shotRect = NSRect(origin: .zero, size: w.frame.size)
        let steps = index < 2 ? onScreenSteps(shown.compactMap { E2EScreenSampler.mean(of: $0.image, part: band, of: shotRect, at: $0.time) }) : -1
        // The strip from the action on (the frames before it show the card at rest).
        let samples = shown.filter { $0.time >= t0 }.compactMap { E2EScreenSampler.mean(of: $0.image, part: strip, of: shotRect, at: $0.time) }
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
        ctx.expect(samples.count >= 5, "\(label): on screen, the card's right part was recorded through the move", "\(samples.count) frames")
        ctx.expect(notRed.isEmpty, "\(label): on screen, the card's right part shows the page on every frame", notRed.prefix(3).map(\.description).joined(separator: ", "))
        ctx.expect(LagPage.fits(page), "\(label): settled, the page is its card's size", LagPage.describe(page))
      }
    }

    // While the shell moves, the root view answers AppKit's first-responder question from its last answer
    // (`RootHostingView.acceptsFirstResponder`); a key press or click asks again. Keys
    // pressed during a slide go where they go after the same toggle at rest: ⌘L opens Lazy Search (in the root view),
    // every letter typed at once lands in it, and after Esc the keyboard is with the page, as at rest — never left in a
    // view of the shell, nor on the window (design rule M12, keyboard home: `KeyboardHome`).
    s.test("lag: keys pressed while the sidebar slides go where they would at rest (⌘L, typing, Esc)", timeout: 120,
           requires: shell.union([.foreground, .realEngine])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let main = try ctx.unwrap(w as? MainWindow, "main window")
      if app.layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
      let restore = LagLayout.dock(app)
      defer { restore() }
      let page: NSView? = try await LagPage.red(ctx, d, w, "Keys")
      await ctx.sleep(0.8)

      /// ⌘← (the sidebar hides or shows), then ⌘L, letters, Esc: mid-slide, or once the slide has ended. Returns who has
      /// the keyboard after.
      @MainActor @discardableResult func round(_ label: String, sliding: Bool) async throws -> String {
        let shown = app.layout.showLeftPanel
        w.makeFirstResponder(nil)
        await ctx.sleep(0.2)
        E2EInput.pressNow(.leftArrow, modifiers: .command, in: w)
        try await ctx.waitUntil("\(label): the shell moves", timeout: 0.5) { main.isShellMoving }
        if !sliding {
          try await ctx.waitUntil("\(label): the slide ends", timeout: 5) { !main.isShellMoving }
          await ctx.sleep(0.3)
        }
        let text = "dew\(Int.random(in: 100...999))"
        await E2EInput.press("l", modifiers: .command, in: w)
        await E2EInput.type(text, in: w)
        try await ctx.waitUntil("\(label): Lazy Search has every letter", timeout: 3) {
          system.currentLazySearchModel?.searchText == text
        }
        ctx.expectEqual(system.currentLazySearchModel?.searchText ?? "", text, "\(label): every letter typed in Lazy Search")
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("\(label): Esc closes it", timeout: 3) { system.env.modals.modal == nil }
        try await ctx.waitUntil("\(label): the slide ends", timeout: 5) { !main.isShellMoving }
        ctx.expect(app.layout.showLeftPanel != shown, "\(label): the sidebar toggled")
        await ctx.sleep(0.3)   // the page's refocus after a modal (the next turn)
        let responder = w.firstResponder
        let name = responder.map { String(describing: type(of: $0)) } ?? "nil"
        let onPage = (responder as? NSView).map { view in page.map { view.isDescendant(of: $0) } ?? false } ?? false
          || name.hasPrefix("RenderWidgetHostView")   // Chromium's view for the page
        ctx.log("\(label): after Esc the keyboard is with \(name)\(onPage ? " (the page)" : "")")
        ctx.expect(onPage, "\(label): after Esc the keyboard is with the page", name)
        return name
      }

      for (label, sliding) in [("hide, at rest", false), ("show, at rest", false), ("hide, mid-slide", true), ("show, mid-slide", true)] {
        try await round(label, sliding: sliding)
      }
      ctx.expect(app.layout.showLeftPanel, "the sidebar shows again")
    }

    // A new workspace named, Return, then Lazy Search right away: the letters typed showed up late. Each key goes
    // to whichever window is key as it's pressed, as the keyboard's do; each round times every letter from its press
    // to Lazy Search's field showing it. ⌘L's rounds are logged, not checked: with no page address to edit (a new
    // workspace, a favorite) ⌘L opens nothing.
    s.test("lag: Lazy Search shows each letter at once right after a new workspace is named (⌘L, ⌘T)", timeout: 180,
           requires: shell.union([.foreground])) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      if app.layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
      let restore = LagLayout.dock(app)
      defer { restore() }
      let start = try ctx.unwrap(app.currentWorkspace, "the current workspace")
      await ctx.sleep(0.5)

      @MainActor func keyWindow() -> NSWindow { NSApp.keyWindow ?? w }
      @MainActor func windowName(_ window: NSWindow?) -> String {
        guard let window else { return "none" }
        return window === w ? "browser" : String(describing: type(of: window))
      }

      /// Types `text` a letter every 40 ms (a quick typist) into the key window, and times each letter from its press to
      /// the field showing it. Returns the slowest letter's wait. `checked` false: logged only (⌘L, below).
      @MainActor func typeTimed(_ label: String, _ text: String, openedAt: Double, monitorBefore: (Int, Int),
                                checked: Bool = true) async throws -> Double {
        let letters = Array(text)
        var pressed: [Double] = []
        var shown = [Double?](repeating: nil, count: letters.count)
        var windows: [String] = []
        var trace: [String] = []
        var longestGap = 0.0
        /// The main thread's longest hold while the first letter isn't shown yet: Lazy Search's own opening (its first
        /// results, laid out), which the first letter queues behind. A letter held or lost shows no such hold.
        var openingHold = 0.0
        // What the field shows.
        @MainActor func field() -> String? { system.currentLazySearchModel == nil ? nil : CommandBarFieldRegistry.field?.stringValue }
        /// What's typed in the field: its text up to an inline completion (the selected rest), which isn't typed.
        @MainActor func typedNow() -> String {
          guard let f = CommandBarFieldRegistry.field else { return "" }
          guard let editor = f.currentEditor() as? NSTextView else { return f.stringValue }
          let text = editor.string as NSString, selected = editor.selectedRange()
          let end = selected.length > 0 && NSMaxRange(selected) == text.length ? selected.location : text.length
          return text.substring(to: end)
        }
        @MainActor func count(_ typed: String) -> Int {
          var count = 0
          while count < letters.count, typed.count > count, Array(typed)[count] == letters[count] { count += 1 }
          return count
        }
        @MainActor func look() -> Int {
          let now = ProcessInfo.processInfo.systemUptime
          let seen = count(typedNow())
          for i in 0..<seen where shown[i] == nil { shown[i] = now }
          return seen
        }
        // Each change of the field's text, timed as it happens (in the key's own handling), so a look that comes late
        // (the test's loop shares the main thread) can't count a letter late.
        let changes = FieldChanges()
        let changed = NotificationCenter.default.addObserver(forName: NSControl.textDidChangeNotification, object: nil, queue: nil) { note in
          let sender = (note.object as AnyObject?).map(ObjectIdentifier.init)
          MainActor.assumeIsolated {
            guard let f = CommandBarFieldRegistry.field, sender == ObjectIdentifier(f) else { return }
            changes.events.append((ProcessInfo.processInfo.systemUptime, typedNow()))
          }
        }
        defer { NotificationCenter.default.removeObserver(changed) }
        var last = ProcessInfo.processInfo.systemUptime
        for letter in letters {
          windows.append(windowName(NSApp.keyWindow))
          pressed.append(ProcessInfo.processInfo.systemUptime)
          if let key = E2EInput.Key.character(letter) { await E2EInput.press(key, in: keyWindow(), hold: 0.008) }
          trace.append(field() ?? "<closed>")
          // 40 ms to the next letter, looking every 5 ms (a main thread that's busy shows as a long gap between looks).
          let next = pressed.last! + 0.04
          while ProcessInfo.processInfo.systemUptime < next {
            let firstPending = shown[0] == nil
            _ = look()
            try? await Task.sleep(for: .milliseconds(5))
            let now = ProcessInfo.processInfo.systemUptime
            longestGap = max(longestGap, now - last)
            if firstPending { openingHold = max(openingHold, now - last) }
            last = now
          }
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while look() < letters.count, ProcessInfo.processInfo.systemUptime < deadline {
          let firstPending = shown[0] == nil
          try? await Task.sleep(for: .milliseconds(5))
          let now = ProcessInfo.processInfo.systemUptime
          longestGap = max(longestGap, now - last)
          if firstPending { openingHold = max(openingHold, now - last) }
          last = now
        }
        for (at, typed) in changes.events {
          for i in 0..<count(typed) where shown[i].map({ at < $0 }) ?? true { shown[i] = at }
        }
        let waits = letters.indices.map { i in shown[i].map { ($0 - pressed[i]) * 1000 } }
        // The first letter waits out Lazy Search's opening (at most 1 s of it) before its 250 ms; every later one has the
        // 250 ms alone. The slowest is judged against 250 ms after that allowance.
        let allowance = min(openingHold, 1) * 1000
        let worst = waits.enumerated().map { i, wait in (wait ?? 5000) - (i == 0 ? allowance : 0) }.max() ?? 0
        let monitor = system.monitor
        if let o = monitor.lastCommandBarOpening {
          func ms(_ t: Double?) -> String { t.map { String(Int((($0 - openedAt) * 1000).rounded())) } ?? "-" }
          ctx.log("\(label): opening (ms after the shortcut's press) key \(ms(o.keyTimestamp)) handler \(ms(o.handlerStarted)) "
                  + "focused \(ms(o.focused)) in handler \(o.focusedInHandler) first edit \(ms(o.firstEdit)); held for page "
                  + "\(o.heldForPage), for field \(o.heldForField); key-downs seen \(monitor.observedKeyDowns - monitorBefore.0), "
                  + "missed by monitors \(monitor.missedByMonitors - monitorBefore.1); app active \(NSApp.isActive)")
        }
        ctx.log("\(label): per-letter wait ms \(waits.map { $0.map { String(Int($0.rounded())) } ?? "never" }); key window "
                + "\(Array(Set(windows)).sorted()); longest main-thread gap \(Int((longestGap * 1000).rounded())) ms, while the "
                + "first letter waited (its allowance) \(Int(allowance.rounded())) ms; held "
                + "\(monitor.heldForCommandBar), released \(monitor.releasedForCommandBar), dropped \(monitor.droppedForCommandBar); "
                + "field \"\(field() ?? "<closed>")\"; after each press \(trace)")
        guard checked else { return worst }
        ctx.expectEqual(field() ?? "", text, "\(label): every letter shows in the field")
        let caughtUpBy = ProcessInfo.processInfo.systemUptime + 2
        while system.currentLazySearchModel.map({ $0.searchText != text }) == true, ProcessInfo.processInfo.systemUptime < caughtUpBy {
          try? await Task.sleep(for: .milliseconds(10))
        }
        ctx.expectEqual(system.currentLazySearchModel?.searchText ?? "", text, "\(label): Lazy Search's rows catch up with every letter")
        return worst
      }

      /// A new workspace named the way a person does it: made, its name field focused by itself, the name typed into the
      /// key window, Return.
      @MainActor func newNamedWorkspace(_ name: String) async throws -> Workspace {
        let created = app.actions.createWorkspace(title: "", icon: "", editTitle: true)
        ctx.onCleanup { if app.library.workspaces.contains(created) { app.actions.deleteWorkspace(created, undoable: false) } }
        try await ctx.waitUntil("its settings open with the name field focused", timeout: 4) {
          guard let (pw, _) = windowShowing("workspaceSettings.name") else { return false }
          return pw.isKeyWindow && (pw.firstResponder as? NSTextView)?.isFieldEditor == true
        }
        await E2EInput.type(name, in: keyWindow(), interval: 0.03)
        await E2EInput.press(.returnKey, in: keyWindow())
        return created
      }

      /// Lazy Search closed as a person closes it. On the New Page's own search (⌘T's) under Modern one Esc closes it (the
      /// page given up where there's one to go back to); under Classic the first Esc clears the typed text and the next
      /// gives the page up, and a workspace's only page stays, its search with it, which ⌘W closes.
      @MainActor func escapeOut() async throws {
        await E2EInput.press(.escape, in: keyWindow())
        if system.env.isEmbeddedNewPageSearch(system.env.modals.modal) {
          try await ctx.waitUntil("Esc clears the typed text", timeout: 2) { system.currentLazySearchModel?.text.isEmpty ?? true }
          await E2EInput.press(.escape, in: keyWindow())
          await ctx.sleep(0.2)
          if system.env.isEmbeddedNewPageSearch(system.env.modals.modal) { await E2EInput.press("w", modifiers: .command, in: keyWindow()) }
        }
        try await ctx.waitUntil("Esc closes it", timeout: 3) { system.env.modals.modal == nil }
      }

      var results: [(String, Double)] = []
      for load in ["bare", "21 workspaces, 1,900 pages"] {
      if load != "bare" {
        let seeded = try await WorkspaceOverviewSpeedSuites.seed(ctx, app)
        ctx.onCleanup {
          for id in seeded.ids { if let ws = app.library.workspace(withID: id) { app.actions.deleteWorkspace(ws, undoable: false) } }
        }
        app.actions.goToWorkspace(start)
        await ctx.sleep(2)
      }
      for opener in ["l", "t"] {
        try await ctx.step("⌘\(opener.uppercased()) in a workspace in use (\(load))") {
          app.actions.goToWorkspace(start)
          await ctx.sleep(0.5)
          let monitorBefore = (system.monitor.observedKeyDowns, system.monitor.missedByMonitors)
          ctx.log("⌘\(opener.uppercased()), workspace in use, \(load): before the shortcut the key window is \(windowName(NSApp.keyWindow)), its first responder "
                  + "\(keyWindow().firstResponder.map { String(describing: type(of: $0)) } ?? "nil"), page \(app.currentWorkspace?.activeTab?.url.map { String($0.absoluteString.prefix(40)) } ?? "none")")
          let openedAt = ProcessInfo.processInfo.systemUptime
          await E2EInput.press(Character(opener), modifiers: .command, in: keyWindow())
          let worst = try await typeTimed("⌘\(opener.uppercased()), workspace in use, \(load)", "hello world", openedAt: openedAt,
                                          monitorBefore: monitorBefore, checked: opener == "t")
          if opener == "t" { results.append(("⌘\(opener.uppercased()), workspace in use, \(load)", worst)) }
          try await escapeOut()
          await ctx.sleep(0.4)
        }
        try await ctx.step("⌘\(opener.uppercased()) right after naming a new workspace (\(load))") {
          let name = "Lag \(Int.random(in: 1000...9999))"
          let created = try await newNamedWorkspace(name)
          // At once, as a person goes on typing.
          let monitorBefore = (system.monitor.observedKeyDowns, system.monitor.missedByMonitors)
          ctx.log("⌘\(opener.uppercased()), new workspace, \(load): before the shortcut the key window is \(windowName(NSApp.keyWindow)), its first responder "
                  + "\(keyWindow().firstResponder.map { String(describing: type(of: $0)) } ?? "nil"), page \(app.currentWorkspace?.activeTab?.url.map { String($0.absoluteString.prefix(40)) } ?? "none")")
          let openedAt = ProcessInfo.processInfo.systemUptime
          await E2EInput.press(Character(opener), modifiers: .command, in: keyWindow())
          let worst = try await typeTimed("⌘\(opener.uppercased()), new workspace, \(load)", "hello world", openedAt: openedAt,
                                          monitorBefore: monitorBefore, checked: opener == "t")
          if opener == "t" { results.append(("⌘\(opener.uppercased()), new workspace, \(load)", worst)) }
          ctx.expectEqual(created.title, name, "the new workspace has its name")
          try await escapeOut()
          await ctx.sleep(0.4)
        }
      }
      }
      for (label, worst) in results {
        ctx.expect(worst < 250, "\(label): every letter shows within 250 ms of its press (the first, of Lazy Search's opening)",
                   "slowest \(Int(worst.rounded())) ms past it")
      }
      app.actions.goToWorkspace(start)
    }

    // Return in a new workspace's name opens Lazy Search there, typing goes into it, and the ⌘T a person presses out of
    // habit right behind keeps it open. A name kept by a click outside opens it too. Esc while creating the workspace
    // cancels it, and a rename of one in use opens nothing.
    s.test("workspace: naming a new workspace with Return opens Lazy Search in it; a ⌘T right behind keeps it open",
           timeout: 60, requires: shell.union([.foreground])) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      if app.layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
      let restore = LagLayout.dock(app)
      defer { restore() }
      let start = try ctx.unwrap(app.currentWorkspace, "the current workspace")
      defer { app.actions.goToWorkspace(start) }
      // Esc on a workspace's only New Page leaves its search under Modern (Classic keeps it open).
      let env = system.env
      let savedMode = env.settings.settings.shortcutMappingMode
      ctx.onCleanup { if env.settings.settings.shortcutMappingMode != savedMode { env.setMappingMode(savedMode) } }
      if savedMode != .modern { env.setMappingMode(.modern) }
      @MainActor func key() -> NSWindow { NSApp.keyWindow ?? w }
      @MainActor func nameFieldHasKeyboard() -> Bool {
        guard let (pw, _) = windowShowing("workspaceSettings.name") else { return false }
        return pw.isKeyWindow && (pw.firstResponder as? NSTextView)?.isFieldEditor == true
      }
      let created = app.actions.createWorkspace(title: "", icon: "", editTitle: true)
      ctx.onCleanup { if app.library.workspaces.contains(created) { app.actions.deleteWorkspace(created, undoable: false) } }
      try await ctx.step("Return in the new workspace's name opens Lazy Search") {
        try await ctx.waitUntil("its name field has the keyboard", timeout: 4) { nameFieldHasKeyboard() }
        await E2EInput.type("Trip", in: key(), interval: 0.03)
        await E2EInput.press(.returnKey, in: key())
        try await ctx.waitUntil("Lazy Search opens with its field taking the keyboard", timeout: 3) {
          system.currentLazySearchModel != nil && CommandBarFieldRegistry.field?.currentEditor() != nil
        }
        ctx.expectEqual(created.title, "Trip", "the workspace has its name")
        ctx.expect(app.currentWorkspace === created, "in the new workspace")
      }
      try await ctx.step("a ⌘T right behind keeps it open, and typing goes into it") {
        await E2EInput.press(Character("t"), modifiers: .command, in: key())
        await ctx.sleep(0.3)
        ctx.expect(system.currentLazySearchModel != nil, "⌘T pressed out of habit keeps Lazy Search open")
        await E2EInput.type("hello", in: key(), interval: 0.04)
        try await ctx.waitUntil("the letters show in its field", timeout: 2) { CommandBarFieldRegistry.field?.stringValue == "hello" }
        // The New Page's own search: under Modern one Esc leaves its field and clears it, the New Page its only page
        // (`CommandEnvironment.modalCenterKeepsLazySearch`).
        await E2EInput.press(.escape, in: key())
        try await ctx.waitUntil("one Esc closes it", timeout: 3) { system.env.modals.modal == nil }
        ctx.expect(app.currentWorkspace?.tabs.count == 1 && app.currentWorkspace?.tabs.first?.isFreshNewPage == true,
                   "the New Page stays, its only page")
        await ctx.sleep(0.4)
      }
      @MainActor func newWorkspace(typing name: String) async throws -> Workspace {
        let ws = app.actions.createWorkspace(title: "", icon: "", editTitle: true)
        ctx.onCleanup { if app.library.workspaces.contains(ws) { app.actions.deleteWorkspace(ws, undoable: false) } }
        try await ctx.waitUntil("its name field has the keyboard", timeout: 4) { nameFieldHasKeyboard() }
        await E2EInput.type(name, in: key(), interval: 0.03)
        return ws
      }
      @MainActor func lazySearchOpens(_ what: String) async throws {
        try await ctx.waitUntil("\(what): Lazy Search opens with its field taking the keyboard", timeout: 3) {
          system.currentLazySearchModel != nil && CommandBarFieldRegistry.field?.currentEditor() != nil
        }
        await E2EInput.press(.escape, in: key())
        try await ctx.waitUntil("Esc closes it", timeout: 3) { system.env.modals.modal == nil }
        await ctx.sleep(0.4)
      }
      try await ctx.step("a name kept by a click outside opens Lazy Search too") {
        let ws = try await newWorkspace(typing: "Clicked")
        // What a click outside the settings runs (`NewWorkspaceClickCancel`, the popover's close).
        WorkspaceSettingsPopover.closedByClickOutside(ws, app: app)
        try await lazySearchOpens("click outside")
        ctx.expectEqual(ws.title, "Clicked", "the typed name is kept")
      }
      // Esc while creating a workspace doesn't create it, so nothing opens.
      try await ctx.step("Esc after typing a name cancels the new workspace and opens nothing") {
        let ws = try await newWorkspace(typing: "Escaped")
        await E2EInput.press(.escape, in: key())
        try await ctx.waitUntil("Esc cancels the new workspace", timeout: 3) { !app.library.workspaces.contains(ws) }
        await ctx.sleep(0.5)
        ctx.expect(system.env.modals.modal == nil, "no Lazy Search for a canceled workspace")
      }
      try await ctx.step("renaming a workspace already in use opens nothing") {
        app.actions.goToWorkspace(created)
        await ctx.sleep(0.4)
        created.liveState.editingAttribute = .title
        try await ctx.waitUntil("its name field has the keyboard", timeout: 4) { nameFieldHasKeyboard() }
        await E2EInput.press(Character("a"), modifiers: .command, in: key())
        await E2EInput.type("Trip renamed", in: key(), interval: 0.03)
        await E2EInput.press(.returnKey, in: key())
        try await ctx.waitUntil("its settings close, renamed", timeout: 3) {
          created.liveState.editingAttribute == nil && created.title == "Trip renamed"
        }
        await ctx.sleep(0.5)
        ctx.expect(system.env.modals.modal == nil, "no Lazy Search for a rename")
      }
    }

    // Follow-up to the test above: what shows where a dark busy page grows is its own color
    // (`darkBusyPageGrows`, below).
    s.test("lag: where a dark busy page grows (the sidebar hiding, focus mode on) it shows its own color, never white (25 rounds)",
           timeout: 300, requires: shell.union([.foreground, .realEngine, .captures])) { ctx in
      // 50 growths: the base build showed white in about 2 in 100 (window images of in-process-GPU runs on a real
      // Mac, 2026-10-27, before this moved to the window stream). The color behind the page, what the strip shows, is checked directly in the specs below; 150 growths is
      // `lag-soak`, run by name.
      try await Self.darkBusyPageGrows(ctx, rounds: 25)
    }

    // The color behind the page (what the strip shows until Chromium paints it) is the page's canvas: the root's
    // background, else body's (CSS propagates it), over the default canvas; modern color spaces in sRGB; and the default
    // again on a page that reports none (about:blank), not the previous page's.
    s.test("lag: behind the page is its canvas color (root over body, translucent, oklch, display-p3, a dark color-scheme), the default after about:blank",
           timeout: 90, requires: shell.union([.realEngine])) { ctx in
      let (d, w) = try await ctx.shell()
      let (page, b) = try await LagPage.painted(ctx, d, w, "Canvas", "rgb(28, 28, 32)")
      @MainActor func backing() -> [Double]? {
        guard let cg = page.layer?.backgroundColor, let c = NSColor(cgColor: cg)?.usingColorSpace(.sRGB) else { return nil }
        return [c.redComponent * 255, c.greenComponent * 255, c.blueComponent * 255]
      }
      @MainActor func describe(_ v: [Double]?) -> String { v.map { String(format: "rgb(%.0f, %.0f, %.0f)", $0[0], $0[1], $0[2]) } ?? "none" }
      // (what, root's and body's styles, the canvas expected within 3). On a Mac whose system preference is light, a
      // root asking for a dark scheme has a dark canvas all the same.
      let cases: [(String, String, String, Expected)] = [
        ("a dark root, a narrower white body", "background: rgb(10, 10, 10)", "background: white; width: 50%", .rgb([10, 10, 10])),
        ("a translucent white body over a black root", "background: black", "background: rgba(255, 255, 255, 0.5)", .rgb([0, 0, 0])),
        ("a translucent black body, no root background", "background: transparent", "background: rgba(0, 0, 0, 0.5)", .rgb([128, 128, 128])),
        ("an oklch root", "background: oklch(0.2 0.02 260)", "background: transparent", .drawn),
        ("a display-p3 root", "background: color(display-p3 0.02 0.1 0.2)", "background: transparent", .drawn),
        ("a dark color-scheme, no backgrounds", "color-scheme: dark; background: transparent", "background: transparent", .defaultCanvas),
        ("a root with only a background image, a black body", "background: linear-gradient(transparent, transparent)",
         "background: black", .defaultCanvas),
        // Page rules reaching every element but body with !important (`*`, `html > :not(body)`, `div`) don't change what the
        // canvas is (a rule turning body white would: CSS gives the canvas body's color then).
        ("a dark color-scheme under hostile page CSS", "color-scheme: dark only; background: transparent", "background: transparent",
         .rgb([18, 18, 18])),
      ]
      let dark = (try? await ctx.js(b, "matchMedia('(prefers-color-scheme: dark)').matches"))?.bool ?? false
      ctx.log("system preference: \(dark ? "dark" : "light")")
      @MainActor func style(_ root: String, _ body: String) async throws {
        _ = try await ctx.js(b, "(document.documentElement.setAttribute('style', '\(root)'), document.body.setAttribute('style', '\(body)'), true)")
      }
      @MainActor func rgb(_ v: JSONValue) -> [Double] { (0..<3).compactMap { v[$0].double } }
      @MainActor func close(_ v: [Double]?, _ expected: [Double]) -> Bool { v.map { zip($0, expected).allSatisfy { abs($0 - $1) <= 3 } } ?? false }
      var wrong: [String] = []
      for (what, root, body, given) in cases {
        // From a known other color each time: a case whose color never arrives can't pass on the previous one's.
        try await style("background: rgb(200, 0, 0)", "background: transparent")
        _ = await ctx.poll(timeout: 3) { close(backing(), [200, 0, 0]) }
        let hostile = what.contains("hostile")
        if hostile {
          _ = try await ctx.js(b, "(() => { const s = document.createElement('style'); s.id = 'hostile'; s.textContent = '* { background: transparent !important; } html > :not(head):not(body), div { background: white !important; }'; document.head.appendChild(s); return true; })()")
        }
        try await style(root, body)
        var expected: [Double] = []
        switch given {
        case .rgb(let v): expected = v
        case .drawn:
          let css = String(root.dropFirst("background: ".count))
          expected = rgb(try await ctx.js(b, "(() => { const s = document.createElement('canvas'); s.width = s.height = 1; const c = s.getContext('2d'); c.fillStyle = '\(css)'; c.fillRect(0, 0, 1, 1); return Array.from(c.getImageData(0, 0, 1, 1).data).slice(0, 3); })()"))
        case .defaultCanvas:
          expected = rgb(try await ctx.js(b, "(() => { const p = document.createElement('div'); p.style.cssText = 'background: Canvas; color-scheme: inherit'; document.documentElement.appendChild(p); const c = getComputedStyle(p).backgroundColor; p.remove(); return c.replace(/[^\\d.,]/g, '').split(',').slice(0, 3).map(Number); })()"))
        }
        var ok = false
        if expected.count == 3 { ok = await ctx.poll(timeout: 3) { close(backing(), expected) } }
        ctx.log("\(what): behind the page \(describe(backing())), expected \(describe(expected.count == 3 ? expected : nil))")
        if !ok { wrong.append("\(what): \(describe(backing())), expected \(describe(expected.count == 3 ? expected : nil))") }
        if hostile { _ = try await ctx.js(b, "(document.getElementById('hostile')?.remove(), true)") }
      }
      ctx.expect(wrong.isEmpty, "behind the page is the page's canvas color", wrong.joined(separator: "; "))
      // Dark again, then a page that reports no color: the default (white), not the dark page's.
      _ = try await ctx.js(b, "(document.documentElement.setAttribute('style', 'background: rgb(28, 28, 32)'), true)")
      _ = await ctx.poll(timeout: 3) { backing().map { $0.allSatisfy { $0 < 60 } } ?? false }
      b.load(URL(string: "about:blank")!)
      let reset = await ctx.poll(timeout: 6) { backing().map { $0.allSatisfy { $0 > 250 } } ?? false }
      ctx.expect(reset, "after about:blank, behind the page is the default again", describe(backing()))
    }

    // A page back from the back-forward cache reports its color on `pageshow`, which can reach the engine ahead of the
    // load start it comes with; the observer only reports again on a change. The color behind it must stay its own
    // (the engine cleared it 1.2 s after the load as a page that never reported).
    s.test("lag: a dark page back from the back-forward cache keeps its color behind it", timeout: 90,
           requires: shell.union([.realEngine])) { ctx in
      let (d, w) = try await ctx.shell()
      let dark = try ctx.fixture("/bfcache", ["color": "202024"]), light = try ctx.fixture("/bfcache", ["color": "f0f0f0"])
      let t = try await ctx.workspace(d, "Back cache", tree: [("p", [])], urls: [dark])
      try await ctx.clickRow(d, w, t["p"])
      let b = try await ctx.readyBrowser(d, w, t["p"], fixtureReady: false)
      let page = b.view
      @MainActor func backing() -> [Double]? {
        guard let cg = page.layer?.backgroundColor, let c = NSColor(cgColor: cg)?.usingColorSpace(.sRGB) else { return nil }
        return [c.redComponent * 255, c.greenComponent * 255, c.blueComponent * 255]
      }
      @MainActor func describe(_ v: [Double]?) -> String { v.map { String(format: "rgb(%.0f, %.0f, %.0f)", $0[0], $0[1], $0[2]) } ?? "none" }
      @MainActor func near(_ expected: [Double]) -> Bool { backing().map { zip($0, expected).allSatisfy { abs($0 - $1) <= 3 } } ?? false }
      try await ctx.waitUntil("behind the dark page, its color", timeout: 6) { near([32, 32, 36]) }
      b.load(light)
      try await ctx.waitUntil("behind the light page, its color", timeout: 10) { near([240, 240, 240]) }
      await ctx.sleep(1.5)
      b.goBack()
      let restored = (try? await ctx.waitForJS(b, "window.__persisted === true", timeout: 10)) != nil
      try ctx.require(restored, "the dark page came back from the back-forward cache (pageshow persisted)")
      let back = await ctx.poll(timeout: 3) { near([32, 32, 36]) }
      ctx.log("back: behind the page \(describe(backing()))")
      await ctx.sleep(2)
      ctx.log("2 s later: behind the page \(describe(backing()))")
      ctx.expect(back && near([32, 32, 36]), "2 s after Back, behind the page is still the dark page's color", describe(backing()))
    }

    // In an SVG (XML) document, `document.createElement` makes an element with no style and no canvas,
    // and the canvas probe threw: the color observer never started and the page reported nothing. An SVG page as the
    // main page reports its colors (the page's own background, the theme's source) and its color is behind it.
    s.test("lag: an SVG document as the page reports its colors, and its color is behind it", timeout: 60,
           requires: shell.union([.realEngine])) { ctx in
      let (d, w) = try await ctx.shell()
      let t = try await ctx.workspace(d, "SVG page", tree: [("s", [])], urls: [try ctx.fixture("/theme/dark.svg")])
      try await ctx.clickRow(d, w, t["s"])
      let b = try await ctx.readyBrowser(d, w, t["s"], fixtureReady: false)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tab = try ctx.unwrap(UUID(uuidString: t["s"]).flatMap(app.findTab), "the SVG page")
      @MainActor func near(_ c: RGBA?) -> Bool { c.map { abs($0.r * 255 - 30) < 3 && abs($0.g * 255 - 30) < 3 && abs($0.b * 255 - 34) < 3 } ?? false }
      let reported = await ctx.poll(timeout: 8) { near(b.state.pageBackgroundColor) }
      ctx.log("reported background \(b.state.pageBackgroundColor.map { String(format: "rgb(%.0f, %.0f, %.0f)", $0.r * 255, $0.g * 255, $0.b * 255) } ?? "none")")
      ctx.expect(reported, "the SVG page reports its background (the color observer runs there)")
      ctx.expect(near(tab.liveState.pageBackgroundColor), "the page's colors reach the theme (its live state)")
      let page = b.view
      let behind = await ctx.poll(timeout: 3) {
        guard let cg = page.layer?.backgroundColor, let c = NSColor(cgColor: cg)?.usingColorSpace(.sRGB) else { return false }
        return abs(c.redComponent * 255 - 30) < 3 && abs(c.greenComponent * 255 - 30) < 3 && abs(c.blueComponent * 255 - 34) < 3
      }
      ctx.expect(behind, "behind the SVG page is its color")
    }

    // Check rendered pixels too. A view that covers the card can still show a white strip or crop a
    // right-aligned control until mouse-up. The right edge stays fixed while the left sidebar moves.
    s.test("lag: divider keeps the page painted and its trailing controls visible", timeout: 90,
           requires: shell.union([.foreground, .realEngine, .captures])) { ctx in
      guard E2EWindowStream.isAvailable else { try ctx.skip("window capture unavailable") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let placement = app.sidebarPlacement
      let oldWidth = app.layout.savedLeftPanelWidth
      let restore = LagLayout.dock(app)
      defer {
        app.sidebarPlacement = placement
        app.layout.leftPanelWidth = oldWidth
        restore()
      }
      app.sidebarPlacement = .left
      app.layout.leftPanelWidth = Metrics.sidebarDefaultWidth
      let (page, web) = try await LagPage.painted(ctx, d, w, "Divider paint", "rgb(32, 36, 40)")
      _ = try await ctx.js(web, """
        (() => {
          const edge = document.createElement('div')
          edge.style.cssText = 'position:fixed;right:0;top:0;bottom:0;width:36px;background:rgb(0,210,80)'
          document.body.appendChild(edge)
          return true
        })()
        """)
      await ctx.sleep(0.3)
      let container = try ctx.unwrap(page.superview, "card")
      let card = container.convert(container.bounds, to: nil)
      let rect = NSRect(origin: .zero, size: w.frame.size)
      let edge = NSRect(x: card.maxX - 20, y: card.midY - 30, width: 6, height: 60)
      let body = edge.offsetBy(dx: -45, dy: 0)
      for dx: CGFloat in [-120, 120] {
        let handle = try ctx.unwrap(E2EViewFrames.frame("sidebar.divider", in: w), "divider")
        let from = CGPoint(x: handle.midX - 2, y: handle.midY)
        let stream = try await E2EWindowStream.start(w, maxFrames: 100)
        ctx.onCleanup { _ = await stream.stop() }
        try await ctx.waitUntil("screen sampling started", timeout: 3) { stream.frameCount > 0 }
        let probe = PageFrameProbe(page: page)
        probe.start()
        let start = ProcessInfo.processInfo.systemUptime
        await E2EInput.drag(from: from, to: CGPoint(x: from.x + dx, y: from.y), in: w, duration: 0.8, hz: 240, holdAtEnd: 0, easing: .linear)
        await ctx.sleep(0.18)
        probe.stop()
        let frames = await stream.stop().filter { $0.contentScale == 1 && $0.time >= start }
        let controls = frames.compactMap { E2EScreenSampler.mean(of: $0.image, part: edge, of: rect, at: $0.time) }
        let content = frames.compactMap { E2EScreenSampler.mean(of: $0.image, part: body, of: rect, at: $0.time) }
        let white = (controls + content).filter { min($0.r, $0.g, $0.b) > 190 }.count
        let missing = controls.filter { $0.g - max($0.r, $0.b) < 50 }.count
        ctx.log("Divider paint \(dx) steps \(probe.cardSteps), resizes \(probe.resizes), frames \(controls.count), white \(white), missing controls \(missing), overhang \(probe.widestOverhang)")
        ctx.expect(probe.cardSteps > 1 && controls.count > 5 && content.count == controls.count, "sampled a moving page")
        ctx.expect(probe.compositor != nil, "sampled the Chromium container as well as its host")
        ctx.expect(probe.widestOverhang <= 12, "no large jump in page width on release")
        ctx.expect(white == 0, "no white flash while resizing")
        ctx.expect(missing == 0, "fixed controls follow the visible right edge")
      }
    }

    s.test("lag: the split divider follows the pointer: both pages stay covered and fit on release", timeout: 180,
           requires: shell.union([.foreground, .realEngine])) { ctx in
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
        ctx.expect(mainProbe.cardSteps > 1 && sideProbe.cardSteps > 1, "both cards follow the pointer while dragging")
        ctx.expect(mainProbe.widestOverhang <= 12 && sideProbe.widestOverhang <= 12, "neither page crops its trailing controls",
                   "\(mainProbe.widestOverhang) / \(sideProbe.widestOverhang) pt")
        ctx.expect(mainProbe.resizes <= mainProbe.cardSteps + 1 && sideProbe.resizes <= sideProbe.cardSteps + 1,
                   "at most one resize per card step and one final fit")
        ctx.expect((w as? MainWindow)?.isResizingDivider == false, "release ends live divider resizing")
        ctx.expect(LagPage.fits(main.view) && LagPage.fits(side), "settled, both pages are their cards' size", "\(LagPage.describe(main.view)); \(LagPage.describe(side))")
        mainProbe.reset(); sideProbe.reset()
      }
      app.effects.setSplitScreen(open: false)
    }

    s.test("lag: a live resize of the window keeps the page over its card, resizes it a few times, and fits it at the end", timeout: 180,
           requires: shell.union([.foreground, .realEngine])) { ctx in
      let (d, w) = try await ctx.shell()
      let page = try await LagPage.red(ctx, d, w, "Resize")
      /// A live resize shrinks the page at most every `BrowserContainerView.liveResizeInterval` (0.1 s; 10 ms for when the
      /// pane reads the clock and when the frame is set).
      @MainActor func shrinksThrottled(_ probe: PageFrameProbe, _ label: String) {
        guard let gap = probe.shortestShrinkGap else { return }
        ctx.log("\(label): shortest time from a page resize to its next shrink \(String(format: "%.3f", gap)) s")
        ctx.expect(gap >= BrowserContainerView.liveResizeInterval - 0.01, "\(label): the page shrinks at most every 0.1 s",
                   String(format: "%.3f s", gap))
      }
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
        // past the pause after which the page fits). Growing, the page is made `liveResizeSlack` larger than its card, so
        // it's resized less often than the window steps; shrinking, it's resized at most every 0.1 s.
        ctx.expect(probe.cardSteps >= 1, "\(label): the window resized", "\(probe.cardSteps) steps")
        if probe.cardSteps >= 6 {
          ctx.expect(probe.resizes < probe.cardSteps, "\(label): the page is resized less often than the window steps", "\(probe.resizes)× in \(probe.cardSteps) steps")
        }
        shrinksThrottled(probe, label)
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
      shrinksThrottled(probe, "back and forth")
      ctx.expect(probe.worstGap <= 0.5, "back and forth: the page covers its card throughout", String(format: "%.1f pt", probe.worstGap))
      ctx.expect(LagPage.fits(page), "back and forth: settled, the page is its card's size", LagPage.describe(page))
    }

    s.test("lag: a system window tile (Fill) settles the page right after the last frame without waiting for delayed live-resize end",
           timeout: 90, requires: shell.union([.foreground, .realEngine])) { ctx in
      let (d, w) = try await ctx.shell()
      let page = try await LagPage.red(ctx, d, w, "TileFill")
      let savedFrame = w.frame
      defer { w.setFrame(savedFrame, display: true) }
      guard let visible = w.screen?.visibleFrame else { try ctx.skip("no screen visible frame") }
      let small = NSRect(x: visible.minX + 80, y: visible.minY + 80,
                         width: min(960, visible.width - 200), height: min(640, visible.height - 160))
      w.setFrame(small, display: true)
      await ctx.sleep(0.2)
      let fillSelector = NSSelectorFromString("_zoomFill:")
      guard w.responds(to: fillSelector) else { try ctx.skip("macOS _zoomFill: unavailable") }
      var lastStepAt: TimeInterval?
      var liveEndAt: TimeInterval?
      var fitAt: TimeInterval?
      let resizeObs = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: w, queue: .main) { _ in
        MainActor.assumeIsolated {
          let now = ProcessInfo.processInfo.systemUptime
          lastStepAt = now
          fitAt = LagPage.fits(page) ? now : nil
        }
      }
      let endObs = NotificationCenter.default.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: w, queue: .main) { _ in
        MainActor.assumeIsolated { liveEndAt = ProcessInfo.processInfo.systemUptime }
      }
      let probe = PageFrameProbe(page: page)
      probe.start()
      let fitObs = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: page, queue: nil) { _ in
        MainActor.assumeIsolated {
          if lastStepAt != nil, LagPage.fits(page), fitAt == nil {
            fitAt = ProcessInfo.processInfo.systemUptime
          }
        }
      }
      defer {
        NotificationCenter.default.removeObserver(fitObs)
        NotificationCenter.default.removeObserver(resizeObs)
        NotificationCenter.default.removeObserver(endObs)
        probe.stop()
      }
      let t0 = ProcessInfo.processInfo.systemUptime
      // Direct `_zoomFill:` triggers the same system tile animation as Window → Move & Resize → Fill / ⌃fn F.
      w.perform(fillSelector, with: nil)
      try await ctx.waitUntil("window finished tiling and page fitted its card", timeout: 3) {
        let now = ProcessInfo.processInfo.systemUptime
        let grew = w.frame.width > small.width + 40
        let stopped = lastStepAt.map { now - $0 >= BrowserContainerView.systemLiveResizeSettleInterval } ?? false
        return grew && stopped && fitAt != nil && LagPage.fits(page)
      }
      try await ctx.waitUntil("system live resize ended", timeout: 3) { liveEndAt != nil }
      let lastMs = ((lastStepAt ?? t0) - t0) * 1000
      let fitMs = ((fitAt ?? t0) - t0) * 1000
      let endMs = ((liveEndAt ?? t0) - t0) * 1000
      let tailAfterLastStep = fitMs - lastMs
      ctx.log(String(format: "Fill: lastStep=%.0f ms, page fitted at %.0f ms (+%.0f ms after last step), didEndLiveResize at %.0f ms (saved %.0f ms), resizes=%d, worstGap=%.1f pt",
                     lastMs, fitMs, tailAfterLastStep, endMs, endMs - fitMs, probe.resizes, probe.worstGap))
      ctx.expect(probe.worstGap <= 0.5, "Fill: the page covers its card throughout", String(format: "%.1f pt", probe.worstGap))
      ctx.expect(LagPage.fits(page), "Fill: settled, the page is its card's size", LagPage.describe(page))
      ctx.expect(tailAfterLastStep >= 0 && tailAfterLastStep < 200, "Fill: page fitted right after the last window frame step",
                 String(format: "lastStep=%.0f ms, fit=%.0f ms, end=%.0f ms", lastMs, fitMs, endMs))
      if endMs - lastMs > 200 {
        ctx.expect(fitMs < endMs, "Fill: page fitted before AppKit's delayed didEndLiveResize",
                   String(format: "fit=%.0f ms, end=%.0f ms", fitMs, endMs))
      }
    }
  }
}

// MARK: Probes

/// A field's text as it changed, with when (the Lazy Search letters test).
@MainActor private final class FieldChanges { var events: [(TimeInterval, String)] = [] }

/// Each run-loop pass (before waiting): the page view's size, and how much of its container it leaves uncovered on the
/// right / bottom (a blank strip).
@MainActor final class PageFrameProbe {
  let page: NSView
  private(set) var samples = 0
  private(set) var resizes = 0
  private(set) var worstGap: CGFloat = 0
  private(set) var lastChange: TimeInterval = 0
  /// The shortest time from one resize of the page to a resize that made it smaller during a live resize (nil: none
  /// came after another), timed as its frame is set (`frameDidChangeNotification`), not when a pass samples it, so a
  /// busy pass can't shorten it. A live resize shrinks the page at most every `BrowserContainerView.liveResizeInterval`;
  /// growing, it follows at once.
  private(set) var shortestShrinkGap: TimeInterval?
  private var frameObserver: NSObjectProtocol?
  private var postedFrames = false
  private var setSize: CGSize?
  private var setAt: TimeInterval?
  /// Passes in which the page's card (its container) had moved or changed size: the animation's visible steps.
  private(set) var cardSteps = 0
  /// Passes in which the page stuck out past its card's right or bottom edge (clipped: hidden, not blank).
  private(set) var overhangs = 0
  /// A width held beyond the visible area hides controls pinned to the right until release.
  private(set) var widestOverhang: CGFloat = 0
  // The compositor can still be wider after its host shrinks. Exclude fixed browser insets.
  private(set) weak var compositor: NSView?
  private var horizontalInsets: CGFloat = 0
  private var lastSize: CGSize?
  private var lastCard: CGRect?
  private var observer: CFRunLoopObserver?

  init(page: NSView) {
    self.page = page
    compositor = page.subviews.first { NSStringFromClass(type(of: $0)) == "DewPageContainerView" }
    horizontalInsets = (compositor?.frame.width ?? page.frame.width) - page.frame.width
  }

  func start() {
    lastSize = page.frame.size
    setSize = page.frame.size
    postedFrames = page.postsFrameChangedNotifications
    page.postsFrameChangedNotifications = true
    frameObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: page, queue: nil) { [weak self] _ in
      MainActor.assumeIsolated { self?.frameSet() }
    }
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
    if let frameObserver { NotificationCenter.default.removeObserver(frameObserver) }
    frameObserver = nil
    page.postsFrameChangedNotifications = postedFrames
  }

  private func frameSet() {
    let size = page.frame.size, now = ProcessInfo.processInfo.systemUptime
    guard let before = setSize, before != size else { return }
    // During the live resize only: when it ends the page fits its card at once, as it should.
    if let setAt, page.window?.inLiveResize == true, size.width < before.width || size.height < before.height {
      shortestShrinkGap = min(shortestShrinkGap ?? .infinity, now - setAt)
    }
    setSize = size
    setAt = now
  }

  func reset() { samples = 0; resizes = 0; worstGap = 0; lastChange = 0; shortestShrinkGap = nil; setAt = nil; setSize = page.frame.size; cardSteps = 0; overhangs = 0; widestOverhang = 0 }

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
    let viewport = (compositor?.frame.width ?? size.width) - horizontalInsets
    widestOverhang = max(widestOverhang, max(size.width, viewport) + page.frame.minX - container.bounds.width)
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

/// The 150-growth soak of `ui/lag: where a dark busy page grows…` (75 rounds), run only when named (`lag-soak`): for PRs
/// that touch page resizing or the color behind the page. A build without the fix failed it with about 95 % odds (window
/// images of in-process-GPU runs, before this moved to the window stream); the routine spec takes 25 rounds of the same body.
final class UILagSoakSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("lag-soak", explicitOnly: true) { s in
      s.summary = "A dark busy page grown 150 times (sidebar hiding, focus mode on): never a white frame where it grows (soak)."
      s.test("lag: where a dark busy page grows (the sidebar hiding, focus mode on) it shows its own color, never white (75 rounds)",
             timeout: 720, requires: [.shellDriver, .fixtures, .foreground, .realEngine, .captures]) { ctx in
        try await UISuites.darkBusyPageGrows(ctx, rounds: 75)
      }
    }]
  }
}

extension UISuites {
  /// Follow-up to the page-resize lag tests: growing, the page is resized once at the start and Chromium
  /// paints the strip it grows by a frame or two later; about 1 run in 15 on a large profile showed one white frame
  /// there. On a dark page (kept busy, so its paints come late), what shows in that strip before the page paints it is
  /// the page's own color. `rounds` of growing each way: 25 in the routine spec, 75 in `lag-soak`.
  /// On screen as ScreenCaptureKit's window stream has it (the page's own pixels, in its GPU process): a window image has
  /// the window as of its last commit, and the AppKit app grows the card on Core Animation from one commit.
  @MainActor static func darkBusyPageGrows(_ ctx: E2EContext, rounds: Int) async throws {
    guard E2EWindowStream.isAvailable else { try ctx.skip("no Screen Recording permission (the window stream needs it)") }
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    if app.layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
    let restore = LagLayout.dock(app)
    defer { restore() }
    let (page, b) = try await LagPage.painted(ctx, d, w, "Grow", "rgb(28, 28, 32)")
    try await ctx.waitUntil("the page reports its dark background", timeout: 5) {
      b.state.pageBackgroundColor.map { $0.r < 0.2 && $0.g < 0.2 && $0.b < 0.2 } ?? false
    }
    // A busy page, as real heavy ones are: its main thread works 20 ms of every frame and 60 ms on each resize
    // (on the base build this didn't make the white much more frequent: what's late is the browser's pass, not the
    // page).
    _ = try await ctx.js(b, "(window.__jank = true, (function f() { const t = performance.now(); while (performance.now() - t < 20) {} if (window.__jank) requestAnimationFrame(f); })(), addEventListener('resize', () => { const t = performance.now(); while (performance.now() - t < 60) {} }), true)")
    ctx.onCleanup { _ = try? await ctx.js(b, "(window.__jank = false, true)") }
    await ctx.sleep(0.5)
    let container = try ctx.unwrap(page.superview, "page container")
    let main = w as? MainWindow
    let focus = try ctx.unwrap(app.commandSystem?.env.shortcuts.shortcuts(for: .focusMode).first, "focus mode's key")
    var events = 0, sampled = 0, frames = 0
    var light: [String: Int] = [:]
    var seen: [String] = []
    // One window stream across all rounds instead of starting and stopping ScreenCaptureKit 50 times.
    let stream = try await E2EWindowStream.start(w, maxFrames: 360)
    // Stopped however the test ends (a failed step mustn't leave it recording into later tests).
    ctx.onCleanup { _ = await stream.stop() }
    try await ctx.waitUntil("the window stream's first frame", timeout: 3) { stream.frameCount > 0 }
    let grows: [(String, () async -> Void, () async -> Void, @MainActor () -> Bool, @MainActor () -> Bool)] = [
      ("⌘← hides the sidebar", { await E2EInput.press(.leftArrow, modifiers: .command, in: w) },
       { await E2EInput.press(.leftArrow, modifiers: .command, in: w) },
       { !app.layout.showLeftPanel }, { app.layout.showLeftPanel }),
      ("focus mode on", { await LagInput.press(focus, in: w) }, { await E2EInput.press(.escape, modifiers: .command, in: w) },
       { app.focus.focusMode }, { !app.focus.focusMode }),
    ]
    for round in 1...rounds {
      for (label, grow, back, grown, restored) in grows {
        let card = container.convert(container.bounds, to: nil)
        // 40 pt inside the card's right edge, mid-height: the strip a page grown leftward (or both ways) exposes.
        let strip = NSRect(x: card.maxX - 48, y: card.midY - 20, width: 8, height: 40)
        _ = stream.drain()
        let t0 = ProcessInfo.processInfo.systemUptime
        await grow()
        _ = await ctx.poll(timeout: 2, interval: 0.02) { grown() }
        // Let the shell slide finish plus a repaint tail on the busy page, and ensure unscaled frames arrived.
        let growStart = CACurrentMediaTime()
        let deadline = growStart + 0.7
        while CACurrentMediaTime() < deadline {
          let elapsed = CACurrentMediaTime() - growStart
          if elapsed >= 0.25 && main?.isShellMoving != true && stream.validFrameCount(since: t0) >= 5 { break }
          await ctx.sleep(0.02)
        }
        // The strip in each frame shown from the growth on (frames ScreenCaptureKit scaled down to fit are left out).
        let shotRect = NSRect(origin: .zero, size: w.frame.size)
        let samples = stream.drain().filter { $0.contentScale == 1 && $0.time >= t0 }
          .compactMap { E2EScreenSampler.mean(of: $0.image, part: strip, of: shotRect, at: $0.time) }
        events += 1
        // Sampled: a few frames from the growth on (the busy page repaints all the time, so the stream has them).
        if samples.count >= 3 { sampled += 1 }
        frames += samples.count
        // White, or anything well lighter than the page's rgb(28, 28, 32).
        let bright = samples.filter { max($0.r, $0.g, $0.b) > 90 }
        if !bright.isEmpty {
          light[label, default: 0] += 1
          if seen.count < 6 { seen.append("round \(round) \(label): \(bright.count) of \(samples.count) frames, \(bright.prefix(2).map(\.description).joined(separator: " "))") }
        }
        await back()
        _ = await ctx.poll(timeout: 2, interval: 0.02) { restored() }
        let backStart = CACurrentMediaTime()
        let backDeadline = backStart + 0.6
        while CACurrentMediaTime() < backDeadline {
          if CACurrentMediaTime() - backStart >= 0.2 && main?.isShellMoving != true { break }
          await ctx.sleep(0.02)
        }
      }
    }
    _ = await stream.stop()
    let total = light.values.reduce(0, +)
    ctx.log("\(events) growths (\(sampled) sampled, \(frames) frames on screen): light frames in \(total) — "
            + grows.map { "\($0.0) \(light[$0.0] ?? 0)" }.joined(separator: ", ") + (seen.isEmpty ? "" : "; " + seen.joined(separator: "; ")))
    ctx.expect(sampled == events, "every growth's strip was sampled on screen", "\(sampled) of \(events)")
    ctx.expect(total == 0, "where the page grows it shows its own dark color on every frame, never white", seen.joined(separator: "; "))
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

@MainActor enum LagPage {
  /// A fixture page painted red in a new workspace, shown in the main pane: its view.
  static func red(_ ctx: E2EContext, _ d: any E2EShellDriving, _ w: NSWindow, _ title: String) async throws -> NSView {
    try await painted(ctx, d, w, title, "rgb(220, 0, 0)").0
  }

  /// A fixture page painted `color` (CSS) in a new workspace, shown in the main pane: its view and browser.
  static func painted(_ ctx: E2EContext, _ d: any E2EShellDriving, _ w: NSWindow, _ title: String,
                      _ color: String) async throws -> (NSView, any BrowserHandle) {
    let t = try await ctx.workspace(d, title, tree: [("r", [])], urls: [try ctx.fixture("/theme/none.html")])
    let id = t["r"]
    try await ctx.clickRow(d, w, id)
    let b = try await ctx.readyBrowser(d, w, id, fixtureReady: false)
    _ = try await ctx.waitForJS(b, "document.readyState === 'complete' && !!document.body", timeout: 10)
    _ = try await ctx.js(b, "(document.body.innerHTML = '', document.documentElement.style.background = document.body.style.background = '\(color)', true)")
    await ctx.sleep(0.5)
    return (b.view, b)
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
