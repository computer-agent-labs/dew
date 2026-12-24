#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// A page that stops working: only that page frosts over, with its card, and
/// the card's buttons do what they say. Each new state is captured in light and dark (`*-light.png`, `*-dark.png`).
extension UISuites {
  func addPageTroubleTests(_ s: E2ESuite) {
    let web: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]

    /// Clicks the card's `button` (reload, wait, goBack) of page `tabID`: the real button, over the page's view.
    @MainActor func clickCard(_ ctx: E2EContext, _ w: NSWindow, _ button: String, _ tabID: String) async throws {
      let id = "pageTrouble.\(button).\(tabID)"
      try await ctx.waitUntil("the card's \(button) on screen", timeout: 3) { E2EViewFrames.frame(id, in: w) != nil }
      let frame = try ctx.unwrap(E2EViewFrames.frame(id, in: w), button)
      let point = NSPoint(x: frame.midX, y: frame.midY)
      // Which view takes a click there (the card's button, never the page's view under it).
      if let content = w.contentView, let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point) {
        let chain = sequence(first: hit, next: { $0.superview }).prefix(6).map { String(describing: type(of: $0)) }
        ctx.log("click \(button): hit \(chain.joined(separator: " < "))")
      }
      await E2EInput.click(at: point, in: w)
    }

    /// What shows now, in light then dark.
    @MainActor func captureBoth(_ ctx: E2EContext, _ app: AppState, _ w: NSWindow, _ name: String) async throws {
      let previous = app.preferences.colorScheme
      for (scheme, label) in [(ColorSchemeSetting.light, "light"), (.dark, "dark")] {
        app.colorScheme = scheme
        try await self.waitAppearance(ctx, in: w, dark: scheme == .dark)
        ctx.capture(w, "\(name)-\(label)")
      }
      app.colorScheme = previous
      _ = await ctx.poll(timeout: 2) { w.contentView.map { UISuites.layersAtRest(in: $0) } ?? true }
    }

    @MainActor func crash(_ handle: any BrowserHandle) {
      // Not awaited: the renderer never answers.
      Task { @MainActor in _ = await DewEngineBootstrap.devTools(handle, method: "Page.crash", params: nil) }
    }

    /// Loads `url` in `b` and waits for the fixture to be ready.
    @MainActor func load(_ ctx: E2EContext, _ b: any BrowserHandle, _ url: URL) async throws {
      b.load(url)
      try await ctx.waitUntil("\(url.path) loaded", timeout: 15) { b.state.url?.path == url.path && !b.state.isLoading }
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 10)
    }

    /// Where `selector`'s middle is in the window (asked while the page still answers).
    @MainActor func windowPoint(_ ctx: E2EContext, _ selector: String, in b: any BrowserHandle) async throws -> NSPoint {
      let r = try await ctx.js(b, "F.rect(\(ctx.jsString(selector)))")
      guard let cx = r["cx"].double, let cy = r["cy"].double else { try ctx.fail("\(selector) not found (\(r.brief()))") }
      let zoom = pow(1.2, b.state.zoomLevel), v = b.view
      return v.convert(NSPoint(x: cx * zoom, y: v.isFlipped ? cy * zoom : v.bounds.height - cy * zoom), to: nil)
    }

    /// Where a click lands in the middle of the page (computed while the page still answers).
    @MainActor func middle(of b: any BrowserHandle) -> NSPoint {
      b.view.convert(NSPoint(x: b.view.bounds.midX, y: b.view.bounds.midY), to: nil)
    }

    s.test("trouble: a stuck page frosts over with its card; Wait hides it; it's asked once more 15 s on, then not again until it answers; the frost goes when it does",
           timeout: 240, requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Stuck", tree: [("stuck", []), ("other", [])],
                                         urls: [try ctx.fixture("/stuck/index.html"), try ctx.fixture("/nav/b.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: tree.ws) }
      let tab = try ctx.unwrap(UUID(uuidString: tree["stuck"]).flatMap(app.findTab), "page")
      try await ctx.clickRow(d, w, tree["stuck"])
      let b = try await ctx.readyBrowser(d, w, tree["stuck"])
      // The band takes the page's dark header (#24292f) first; the frost must never change it.
      @MainActor func bandIsHeader() -> Bool {
        if case .solid(let c)? = tab.liveState.toolbarAppearance { return c.r < 0.2 && c.g < 0.2 && c.b < 0.25 }
        return false
      }
      try await ctx.waitUntil("the band takes the page's header color", timeout: 10) { bandIsHeader() }
      let band = tab.liveState.toolbarAppearance
      let point = middle(of: b)
      _ = try await ctx.js(b, "stickFor(100000)")
      await ctx.sleep(0.3)  // the page sticks on its own timer 50 ms on: the click below must find it stuck
      let stuckAt = Date()
      // An input the page never takes starts the engine's hang monitor (15 s).
      await E2EInput.click(at: point, in: w)
      try await ctx.waitUntil("the card shows", timeout: 30) { tab.liveState.trouble == .notResponding }
      ctx.metric("trouble.not_responding_card_after", Date().timeIntervalSince(stuckAt) * 1000)
      try await self.windowAtRest(ctx, "the card shown", in: w)
      try await captureBoth(ctx, app, w, "not-responding")
      ctx.expect(tab.liveState.toolbarAppearance == band, "the band keeps the page's color, never the frost's",
                 "\(String(describing: band)) → \(String(describing: tab.liveState.toolbarAppearance))")

      try await clickCard(ctx, w, "wait", tree["stuck"])
      try await ctx.waitUntil("Wait hides the card", timeout: 3) { tab.liveState.trouble == nil }
      let waitedAt = Date()
      try await self.windowAtRest(ctx, "the card hidden", in: w)
      ctx.capture(w, "not-responding-after-wait")
      try await ctx.waitUntil("asked once more, still stuck", timeout: 30) { tab.liveState.trouble == .notResponding }
      let again = Date().timeIntervalSince(waitedAt)
      ctx.metric("trouble.not_responding_second_ask_after", again * 1000)
      ctx.expect(again > 12 && again < 24, "about 15 s after Wait", "\(again) s")
      try await clickCard(ctx, w, "wait", tree["stuck"])
      try await ctx.waitUntil("Wait hides it again", timeout: 3) { tab.liveState.trouble == nil }
      // Not a third time while it's still stuck, even after more input.
      await E2EInput.click(at: point, in: w)
      let askedAgain = await ctx.poll(timeout: 20) { tab.liveState.trouble != nil }
      ctx.expect(!askedAgain, "not asked a third time")
      // Hidden and shown again, still stuck: still not (the count of asks stays with the page until it answers).
      try await ctx.clickRow(d, w, tree["other"])
      _ = try await ctx.readyBrowser(d, w, tree["other"])
      try await ctx.clickRow(d, w, tree["stuck"])
      try await ctx.waitUntil("the stuck page is shown again", timeout: 3) { app.runtime.visibleTabIDs.contains(tab.id) }
      try await self.windowAtRest(ctx, "the stuck page shown again", in: w)
      await E2EInput.click(at: point, in: w)
      let askedAfterSwitch = await ctx.poll(timeout: 18) { tab.liveState.trouble != nil }
      ctx.expect(!askedAfterSwitch, "switching away and back doesn't ask again")

      // It gets going again (its script ends), then sticks again: a new spell asks again, and the frost goes by itself
      // when it answers.
      try await ctx.waitForJS(b, "!!window.__result.busyEnded", timeout: 40)
      _ = try await ctx.js(b, "stickFor(25000)")
      await ctx.sleep(0.3)
      await E2EInput.click(at: point, in: w)
      try await ctx.waitUntil("a new spell asks again", timeout: 30) { tab.liveState.trouble == .notResponding }
      try await ctx.waitUntil("the frost goes when it answers", timeout: 30) { tab.liveState.trouble == nil }
      ctx.expect(!tab.liveState.isCrashed && d.e2eBrowser(tabID: tree["stuck"]) === b, "nothing was ended")
      try await self.windowAtRest(ctx, "the frost gone", in: w)
      ctx.capture(w, "not-responding-answered")
    }

    s.test("trouble: Reload on a stuck page's card ends its renderer and reloads it in place, keeping Back; the sidebar and other pages work meanwhile",
           timeout: 180, requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Stuck reload", tree: [("stuck", []), ("other", [])],
                                         urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: tree.ws) }
      let crashStart = Date().addingTimeInterval(-1)
      // Ending the stuck renderer is intended: a report it may leave (written up to ~20 s later) isn't a finding.
      ctx.onCleanup { ctx.runner.acknowledgeRendererCrashes(from: crashStart, to: Date().addingTimeInterval(25)) }
      var pageCrashes = 0
      let countCrash = app.runtime.onPageCrash
      app.runtime.onPageCrash = { reason in pageCrashes += 1; countCrash?(reason) }
      defer { app.runtime.onPageCrash = countCrash }
      let tab = try ctx.unwrap(UUID(uuidString: tree["stuck"]).flatMap(app.findTab), "page")
      try await ctx.clickRow(d, w, tree["stuck"])
      let b = try await ctx.readyBrowser(d, w, tree["stuck"])
      let stuck = try ctx.fixture("/stuck/index.html")
      try await load(ctx, b, stuck)
      let point = middle(of: b)
      _ = try await ctx.js(b, "stickFor(0)")
      await ctx.sleep(0.3)
      await E2EInput.click(at: point, in: w)
      try await ctx.waitUntil("the card shows", timeout: 30) { tab.liveState.trouble == .notResponding }

      // The sidebar and the other pages keep working. The stuck page keeps its card, hidden and shown again.
      try await ctx.clickRow(d, w, tree["other"])
      let other = try await ctx.readyBrowser(d, w, tree["other"])
      ctx.expectEqual(other.state.title, "Nav B", "another page opens")
      try await ctx.clickRow(d, w, tree["stuck"])
      try await ctx.waitUntil("the stuck page is shown again", timeout: 3) { app.runtime.visibleTabIDs.contains(tab.id) }
      _ = await ctx.poll(timeout: 0.5) { tab.liveState.trouble != .notResponding }
      ctx.expect(tab.liveState.trouble == .notResponding, "shown again, still stuck: its card is still there")

      var sawCrashCard = false
      try await clickCard(ctx, w, "reload", tree["stuck"])
      try await ctx.waitUntil("reloaded in place", timeout: 20) {
        if tab.liveState.trouble?.isCrashed == true { sawCrashCard = true }
        return d.e2eBrowser(tabID: tree["stuck"]) === b && !b.state.isCrashed && !b.state.isLoading
          && b.state.url?.path == stuck.path && tab.liveState.trouble == nil
      }
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 10)
      ctx.expect(!sawCrashCard, "no crash card: Dew ended it")
      ctx.expectEqual(pageCrashes, 0, "not counted as a page crash")
      ctx.expect(tab.liveState.canGoBack, "Back is there")
      try await self.windowAtRest(ctx, "reloaded page shown", in: w)
      ctx.capture(w, "not-responding-reloaded")
      app.runtime.goBack(tab)
      try await ctx.waitUntil("Back goes to the page before", timeout: 10) {
        b.state.url?.path == "/nav/a.html" && !b.state.isLoading
      }
    }

    s.test("trouble: a click whose own handler freezes the page brings the card 15 s later; Reload brings the page back",
           timeout: 120, requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Click freezes", tree: [("page", [])], urls: [try ctx.fixture("/nav/a.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: tree.ws) }
      let crashStart = Date().addingTimeInterval(-1)
      ctx.onCleanup { ctx.runner.acknowledgeRendererCrashes(from: crashStart, to: Date().addingTimeInterval(25)) }
      let tab = try ctx.unwrap(UUID(uuidString: tree["page"]).flatMap(app.findTab), "page")
      try await ctx.clickRow(d, w, tree["page"])
      let b = try await ctx.readyBrowser(d, w, tree["page"])
      let stuck = try ctx.fixture("/stuck/index.html")
      try await load(ctx, b, stuck)
      let point = try await windowPoint(ctx, "#freeze", in: b)
      // The page answers until this click: its `click` handler is what sticks.
      let clickedAt = Date()
      await E2EInput.click(at: point, in: w)
      try await ctx.waitUntil("the card shows", timeout: 30) { tab.liveState.trouble == .notResponding }
      let after = Date().timeIntervalSince(clickedAt)
      ctx.metric("trouble.click_freezes_card_after", after * 1000)
      ctx.expect(after > 12, "after the 15 s wait, not before", "\(after) s")
      try await self.windowAtRest(ctx, "the card shown", in: w)
      try await clickCard(ctx, w, "reload", tree["page"])
      try await ctx.waitUntil("reloaded in place", timeout: 20) {
        d.e2eBrowser(tabID: tree["page"]) === b && !b.state.isCrashed && !b.state.isLoading && b.state.url?.path == stuck.path
          && tab.liveState.trouble == nil
      }
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 10)
      ctx.expect(tab.liveState.canGoBack, "Back is there")
    }

    s.test("trouble: a click that freezes the page while the answer to an earlier question is on its way is watched too: the card shows 15 s later",
           timeout: 120, requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Answer on its way", tree: [("page", [])], urls: [try ctx.fixture("/nav/a.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: tree.ws) }
      let crashStart = Date().addingTimeInterval(-1)
      ctx.onCleanup { ctx.runner.acknowledgeRendererCrashes(from: crashStart, to: Date().addingTimeInterval(25)) }
      let tab = try ctx.unwrap(UUID(uuidString: tree["page"]).flatMap(app.findTab), "page")
      try await ctx.clickRow(d, w, tree["page"])
      let b = try await ctx.readyBrowser(d, w, tree["page"])
      let stuck = try ctx.fixture("/stuck/index.html")
      try await load(ctx, b, stuck)
      let freeze = try await windowPoint(ctx, "#freeze", in: b)
      try await ctx.env.ensureForeground(w)
      // The question goes out; the page answers at once, and its answer waits in this (the browser's main) thread's
      // queue while the thread is held. The click that freezes the page goes in before that answer is read: the answer
      // predates the click, and only a question after it can tell the page is stuck.
      DewEngineBootstrap.testAskPageToAnswer(b)
      usleep(400_000)
      let clickedAt = Date()
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        if let e = E2EInput.mouseEvent(type, at: freeze, in: w, pressure: type == .leftMouseDown ? 1 : 0) { NSApp.sendEvent(e) }
      }
      try await ctx.waitUntil("the card shows", timeout: 35) { tab.liveState.trouble == .notResponding }
      let after = Date().timeIntervalSince(clickedAt)
      ctx.metric("trouble.answer_on_its_way_card_after", after * 1000)
      ctx.expect(after > 12, "after the 15 s wait, not before", "\(after) s")
      try await self.windowAtRest(ctx, "the card shown", in: w)
      try await clickCard(ctx, w, "reload", tree["page"])
      try await ctx.waitUntil("reloaded in place", timeout: 20) {
        d.e2eBrowser(tabID: tree["page"]) === b && !b.state.isCrashed && !b.state.isLoading && tab.liveState.trouble == nil
      }
    }

    s.test("trouble: Reload on a stuck page ends the renderer it shares with another page of its site; that page isn't shown or counted as crashed and reloads when shown",
           timeout: 150, requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Shared renderer", tree: [("stuck", [])], urls: [try ctx.fixture("/stuck/index.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: tree.ws) }
      let crashStart = Date().addingTimeInterval(-1)
      ctx.onCleanup { ctx.runner.acknowledgeRendererCrashes(from: crashStart, to: Date().addingTimeInterval(25)) }
      var pageCrashes = 0
      let countCrash = app.runtime.onPageCrash
      app.runtime.onPageCrash = { reason in pageCrashes += 1; countCrash?(reason) }
      defer { app.runtime.onPageCrash = countCrash }
      let tab = try ctx.unwrap(UUID(uuidString: tree["stuck"]).flatMap(app.findTab), "page")
      let workspace = try ctx.unwrap(UUID(uuidString: tree.ws).flatMap(app.library.workspace(withID:)), "workspace")
      try await ctx.clickRow(d, w, tree["stuck"])
      let b = try await ctx.readyBrowser(d, w, tree["stuck"])
      // A page it opens keeps it as its opener: same site, same browsing context group, the same renderer.
      _ = try await ctx.js(b, "(window.open('/nav/b.html'), true)", userGesture: true)
      try await ctx.waitUntil("the page it opened, loaded", timeout: 15) {
        guard let o = workspace.tabs.first(where: { $0.id != tab.id }), let ob = app.runtime.browser(for: o) else { return false }
        return ob.state.url?.path == "/nav/b.html" && !ob.state.isLoading
      }
      let opened = try ctx.unwrap(workspace.tabs.first { $0.id != tab.id }, "opened page")
      let openedBrowser = try ctx.unwrap(app.runtime.browser(for: opened), "its browser")
      try await ctx.waitForJS(openedBrowser, "window.__ready === true", timeout: 10)
      let stuckPIDs = await b.rendererProcessIDs(), openedPIDs = await openedBrowser.rendererProcessIDs()
      ctx.log("renderers: stuck page \(stuckPIDs), opened page \(openedPIDs)")
      if Set(stuckPIDs).isDisjoint(with: openedPIDs) { try ctx.envBlocked("the two pages got separate renderers") }

      try await ctx.clickRow(d, w, tree["stuck"])
      _ = try await ctx.readyBrowser(d, w, tree["stuck"])
      let point = middle(of: b)
      _ = try await ctx.js(b, "stickFor(0)")
      await ctx.sleep(0.3)
      await E2EInput.click(at: point, in: w)
      try await ctx.waitUntil("the card shows", timeout: 30) { tab.liveState.trouble == .notResponding }
      var openedStates: [String] = []
      try await clickCard(ctx, w, "reload", tree["stuck"])
      try await ctx.waitUntil("the stuck page reloaded in place, the other page's renderer gone too", timeout: 20) {
        let now = String(describing: opened.liveState.trouble)
        if openedStates.last != now { openedStates.append(now) }
        return d.e2eBrowser(tabID: tree["stuck"]) === b && !b.state.isCrashed && !b.state.isLoading && tab.liveState.trouble == nil
          && openedBrowser.state.isCrashed
      }
      _ = await ctx.poll(timeout: 1) {
        let now = String(describing: opened.liveState.trouble)
        if openedStates.last != now { openedStates.append(now) }
        return pageCrashes != 0 || opened.liveState.trouble != nil
      }
      ctx.expectEqual(pageCrashes, 0, "neither page counted as crashed")
      ctx.expect(opened.liveState.trouble == nil && openedStates.allSatisfy { $0 == "nil" }, "the other page: no crash card",
                 openedStates.joined(separator: " → "))
      try await ctx.clickRow(d, w, opened.id.uuidString)
      try await ctx.waitUntil("the other page reloads in place when shown", timeout: 20) {
        app.runtime.browser(for: opened) === openedBrowser && !openedBrowser.state.isCrashed && !openedBrowser.state.isLoading
          && openedBrowser.state.title == "Nav B" && opened.liveState.trouble == nil
      }
      ctx.expectEqual(pageCrashes, 0, "still none")
    }

    s.test("trouble: a page that sticks while a slow navigation waits shows the stuck card and the slow page's toast goes; after Wait, still waiting, the toast is back",
           timeout: 150, requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let f = try ctx.unwrap(ctx.fixtures, "fixtures")
      ctx.onCleanup { _ = await f.get("/__next", ["path": "/nav/b.html"]) }
      let tree = try await ctx.workspace(d, "Slow then stuck", tree: [("page", [])], urls: [try ctx.fixture("/nav/a.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: tree.ws) }
      let tab = try ctx.unwrap(UUID(uuidString: tree["page"]).flatMap(app.findTab), "page")
      ctx.onCleanup { app.runtime.stop(tab) }
      try await ctx.clickRow(d, w, tree["page"])
      let b = try await ctx.readyBrowser(d, w, tree["page"])
      try await load(ctx, b, try ctx.fixture("/stuck/index.html"))
      let point = middle(of: b)
      let toastID = "slowPage.\(tab.id.uuidString)"
      @MainActor func toast() -> Toast? { app.toasts.visibleToasts.first { $0.id == toastID } }
      // The page showing will stick 22 s from now, once the wait's toast is up (scheduled now: while a navigation is
      // pending, a script can't be run in it from here).
      _ = try await ctx.js(b, "(setTimeout(function () { busy(60000); }, 22000), true)")
      let sticksAt = Date().addingTimeInterval(22)
      // The next page's server answers in 90 s: the slow page's toast at 20 s, over the page still showing.
      _ = await f.get("/__next", ["path": "/nav/b.html", "delay": "90000"])
      b.load(try ctx.fixture("/nav/b.html"))
      try await ctx.waitUntil("the navigation is pending", timeout: 5) { tab.liveState.navigationPendingSince != nil }
      let pendingSince = tab.liveState.navigationPendingSince
      try await ctx.waitUntil("the toast says it's still waiting", timeout: 25) { toast() != nil }
      // The page still showing sticks, and a click goes unanswered: the stuck card, and the wait's toast gives way to it.
      let left = sticksAt.timeIntervalSinceNow + 0.5
      if left > 0 { await ctx.sleep(left) }
      ctx.expect(toast() != nil, "the wait's toast is up as the page sticks")
      await E2EInput.click(at: point, in: w)
      try await ctx.waitUntil("the stuck card shows", timeout: 30) { tab.liveState.trouble == .notResponding }
      try await ctx.waitUntil("the slow page's toast goes while the card shows", timeout: 3) { toast() == nil }
      ctx.expect(tab.liveState.navigationPendingSince == pendingSince, "the same navigation still waits")
      ctx.capture(w, "slow-then-stuck")
      // Wait: the card goes, the navigation still waits, and its toast is back at once.
      try await clickCard(ctx, w, "wait", tree["page"])
      try await ctx.waitUntil("the card goes", timeout: 3) { tab.liveState.trouble == nil }
      try await ctx.waitUntil("the toast is back at once", timeout: 1.5) { toast() != nil }
      ctx.expect(tab.liveState.navigationPendingSince == pendingSince, "the same navigation")
      ctx.expectEqual(toast()?.title, "Still waiting for \(try ctx.unwrap(try ctx.fixture("/nav/b.html").host(), "host"))…", "the wait's words")
    }

    s.test("trouble: a crashed page shows its last picture frosted with Reload (the error page's look without one); Reload keeps Back; crashing again within 30 s says so, with Go Back",
           timeout: 180, requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Crashed", tree: [("crash", [])], urls: [try ctx.fixture("/nav/a.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: tree.ws) }
      let crashStart = Date().addingTimeInterval(-1)
      // The renderer crashes are intended: their reports (written up to ~20 s later) aren't findings.
      ctx.onCleanup { ctx.runner.acknowledgeRendererCrashes(from: crashStart, to: Date().addingTimeInterval(25)) }
      let tab = try ctx.unwrap(UUID(uuidString: tree["crash"]).flatMap(app.findTab), "page")
      try await ctx.clickRow(d, w, tree["crash"])
      let b = try await ctx.readyBrowser(d, w, tree["crash"])
      let stuck = try ctx.fixture("/stuck/index.html")
      try await load(ctx, b, stuck)
      try await ctx.waitUntil("a picture of the page", timeout: 10) { b.lastPicture?.url?.path == stuck.path }
      // The band takes the page's dark header (#24292f) from a top-color capture, which can come after the picture: the
      // band before it is the previous page's.
      try await ctx.waitUntil("the band takes the page's header color", timeout: 10) {
        if case .solid(let c)? = tab.liveState.toolbarAppearance { return c.r < 0.2 && c.g < 0.2 && c.b < 0.25 }
        return false
      }
      let band = tab.liveState.toolbarAppearance
      // The picture's cost: made off the main thread from the top color's own captures (no capture of its own).
      let stats = DewEngineBootstrap.diagnostics(b)
      @MainActor func stat(_ key: String) -> Double { (stats[key] as? NSNumber)?.doubleValue ?? -1 }
      let captures = max(1, stat("topColorSampleCount"))
      ctx.metric("trouble.picture_per_capture", stat("pagePictureMicros") / captures / 1000)
      ctx.metric("trouble.strip_analysis_per_capture", stat("topStripAnalysisMicros") / captures / 1000)
      ctx.metric("trouble.picture_bytes", stat("pagePictureBytes"), unit: "bytes")
      ctx.metric("trouble.pictures", stat("pagePictureCount"), unit: "count")
      ctx.metric("trouble.captures", stat("topColorSampleCount"), unit: "count")
      if let picture = b.lastPicture?.image { ctx.log("picture \(picture.width)×\(picture.height) px") }

      crash(b)
      try await ctx.waitUntil("the crash card shows", timeout: 10) { tab.liveState.trouble == .crashed(again: false) }
      ctx.expect(tab.liveState.troublePicture != nil, "with the page's last picture behind the frost")
      ctx.expect(d.e2eBrowser(tabID: tree["crash"]) === b, "not recreated")
      ctx.expect(tab.liveState.toolbarAppearance == band, "the band keeps the page's color",
                 "\(String(describing: band)) → \(String(describing: tab.liveState.toolbarAppearance))")
      try await self.windowAtRest(ctx, "the crash card shown", in: w)
      try await captureBoth(ctx, app, w, "crashed")
      // What the page's own view shows after the crash, without Dew's cover (does it keep its last frame?).
      let picture = tab.liveState.troublePicture
      tab.liveState.trouble = nil
      try await self.windowAtRest(ctx, "the cover gone", in: w)
      ctx.capture(w, "crashed-page-view-uncovered")
      tab.liveState.trouble = .crashed(again: false)
      // No picture of the page: the error page's look.
      tab.liveState.troublePicture = nil
      try await self.windowAtRest(ctx, "the card without a picture", in: w)
      try await captureBoth(ctx, app, w, "crashed-no-picture")
      tab.liveState.troublePicture = picture
      try await self.windowAtRest(ctx, "the card drawn again before its button is looked up", in: w)

      try await clickCard(ctx, w, "reload", tree["crash"])
      try await ctx.waitUntil("reloaded in place", timeout: 20) {
        d.e2eBrowser(tabID: tree["crash"]) === b && !b.state.isCrashed && !b.state.isLoading && b.state.url?.path == stuck.path
          && tab.liveState.trouble == nil
      }
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 10)
      ctx.expect(app.runtime.isFollowingCrashReload(of: tab), "its reload is followed for 30 s")
      ctx.expect(tab.liveState.canGoBack, "Back still works")

      // Crashing again within 30 s of that reload: it says so, with Go Back.
      crash(b)
      try await ctx.waitUntil("it says it crashed again", timeout: 10) { tab.liveState.trouble == .crashed(again: true) }
      _ = await ctx.poll(timeout: 1) { !(tab.liveState.isCrashed && b.state.isCrashed) }
      ctx.expect(tab.liveState.isCrashed && b.state.isCrashed, "not reloaded by itself")
      try await captureBoth(ctx, app, w, "crashed-again")
      let againPicture = tab.liveState.troublePicture
      tab.liveState.troublePicture = nil
      try await self.windowAtRest(ctx, "the card without a picture", in: w)
      try await captureBoth(ctx, app, w, "crashed-again-no-picture")
      tab.liveState.troublePicture = againPicture
      try await self.windowAtRest(ctx, "the card drawn again before its button is looked up", in: w)
      try await clickCard(ctx, w, "goBack", tree["crash"])
      try await ctx.waitUntil("Go Back goes to the page before", timeout: 15) {
        b.state.url?.path == "/nav/a.html" && !b.state.isLoading && !b.state.isCrashed && tab.liveState.trouble == nil
      }
      ctx.expect(d.e2eBrowser(tabID: tree["crash"]) === b, "in the same browser")
      ctx.expect(tab.liveState.canGoForward, "Forward goes back to the crashed page's address")
    }

    s.test("trouble: a WebKit page whose process ends while its alert shows loses the alert and shows the crash card",
           requires: web) { ctx in
      let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
      let tree = try await ctx.workspace(d, "Crashed alert", tree: [("crash", [])], urls: [try ctx.fixture("/dialogs/")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: tree.ws) }
      ctx.onCleanup { app.cards.dismissAllInWindow() }
      let tab = try ctx.unwrap(UUID(uuidString: tree["crash"]).flatMap(app.findTab), "page")
      let b = try await WebKitRoutingE2ESuites.shown(ctx, app, d, w, tree["crash"])
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 10)
      let pid = try ctx.unwrap(EngineSuites.pageProcessID(b), "the page's web content process")
      let cards = PageCards.presenter(for: tab.id)
      @MainActor func alertShows() -> Bool {
        if case .jsDialog? = cards.current { return true }
        return false
      }
      // Later than this script's own answer, which the alert would otherwise hold up.
      _ = try await ctx.js(b, "(setTimeout(function () { document.getElementById('alert').click(); }, 200), true)")
      try await ctx.waitUntil("its alert shows", timeout: 5) { alertShows() }
      try await self.windowAtRest(ctx, "its alert shown", in: w)
      try await captureBoth(ctx, app, w, "webkit-alert")

      kill(pid, SIGKILL)
      try await ctx.waitUntil("the crash card shows", timeout: 10) { tab.liveState.trouble == .crashed(again: false) }
      try await self.windowAtRest(ctx, "the crash card shown", in: w)
      try await captureBoth(ctx, app, w, "webkit-alert-crashed")
      ctx.expect(!alertShows(), "its alert went with its process")
      ctx.expect(cards.current == nil, "no other card of the page's shows over it")
    }

    s.test("trouble: a page's questions go with its process on both engines: its location and sign-in cards answered no, its file panel closed, its sound and player gone",
           timeout: 300, requires: web) { ctx in
      let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
      try ctx.forgetSitePermissions([.geolocation])
      ctx.onCleanup { try? ctx.forgetSitePermissions([.geolocation]) }
      let crashStart = Date().addingTimeInterval(-1)
      ctx.onCleanup { ctx.runner.acknowledgeRendererCrashes(from: crashStart, to: Date().addingTimeInterval(25)) }
      ctx.onCleanup { app.cards.dismissAllInWindow() }
      @MainActor func panels() -> [NSOpenPanel] { NSApp.windows.compactMap { $0 as? NSOpenPanel }.filter(\.isVisible) }
      ctx.onCleanup { panels().forEach { $0.cancel(nil) } }
      let fixtures = try ctx.unwrap(ctx.fixtures, "fixtures")
      let chooser = "(() => { const i = document.createElement('input'); i.type = 'file'; document.body.appendChild(i); i.click(); return true })()"

      for engine in [PageEngine.webkit, .chromium] {
        let tag = engine.rawValue
        @MainActor func page(_ path: String, _ query: [String: String] = [:]) async throws -> (BrowserTab, any BrowserHandle) {
          let (tab, b) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, path, query: query, alt: engine == .chromium)
          try await ctx.waitUntil("\(tag): the page shows", timeout: 20) {
            !b.state.isLoading && !b.state.awaitsFirstDraw && app.runtime.shownView(for: tab) === b.view
          }
          ctx.expect(b.pageEngine == engine, "\(tag): a \(tag) page", b.pageEngine.rawValue)
          return (tab, b)
        }
        @MainActor func killPage(_ tab: BrowserTab, _ b: any BrowserHandle) async throws {
          let pid = try ctx.unwrap(EngineSuites.pageProcessID(b), "\(tag): the page's process")
          kill(pid, SIGKILL)
          try await ctx.waitUntil("\(tag): the crash card shows", timeout: 10) {
            if case .crashed = tab.liveState.trouble { return true } else { return false }
          }
          try await self.windowAtRest(ctx, "\(tag): the crash card shown", in: w)
        }
        /// The page's window with the file panel over it (a window capture alone leaves the panel out).
        @MainActor func captureWithPanels(_ name: String) {
          let ids = (panels().map(\.windowNumber) + [w.windowNumber]).map { CGWindowID($0) }
          if let image = WebKitRoutingE2ESuites.ownWindowsImage(ids), let png = E2ECapture.pngData(image) {
            _ = ctx.attach(png, name: "\(name).png", allowedWhenPrivate: true)
          }
        }

        // A site's question and a sign-in asked while it waits: both cards up, then the process ends.
        do {
          let (tab, b) = try await page("/nav/a.html")
          let cards = PageCards.presenter(for: tab.id)
          @MainActor func location() -> ModalPresenter.Modal? {
            cards.all.first { if case .permission(let r, _) = $0 { r.kinds.contains(.geolocation) } else { false } }
          }
          @MainActor func signIn() -> (any HTTPAuthRequest)? {
            for modal in cards.all { if case .httpAuth(let r) = modal { return r } }
            return nil
          }
          let site = fixtures.url("/", alt: engine == .chromium)
          let setting = ctx.engine.contentSetting(.geolocation, origin: site, profile: .shared)
          _ = try await ctx.js(b, "(setTimeout(() => navigator.geolocation.getCurrentPosition(() => {}, () => {}), 0), true)", userGesture: true)
          try await ctx.waitUntil("\(tag): its location card shows", timeout: 15) { location() != nil }
          let auth = fixtures.url("/auth/basic", ["user": "dew", "pass": "os", "page": "crash-\(tag)"], alt: engine == .chromium)
          b.load(auth)
          try await ctx.waitUntil("\(tag): its sign-in card shows", timeout: 15) { signIn() != nil }
          let asked = try ctx.unwrap(signIn(), "\(tag): the sign-in")
          try await self.windowAtRest(ctx, "\(tag): both cards shown", in: w)
          ctx.capture(w, "cards-\(tag)-before-crash")
          try await killPage(tab, b)
          ctx.expect(location() == nil, "\(tag): its location card went with its process")
          ctx.expect(signIn() == nil, "\(tag): its sign-in card went with its process")
          ctx.expect((asked as? KeychainHTTPAuthRequest)?.responded == true,
                     "\(tag): the sign-in, with Dew Keychain beside it, answered (Cancel)", String(describing: type(of: asked)))
          // The sign-in's navigation doesn't go on to its server's 401 page once answered: the crash card stays.
          var left: String?
          _ = await ctx.poll(timeout: 3, interval: 0.1) {
            if case .crashed = tab.liveState.trouble {} else { left = "the crash card went" }
            if b.state.documentURL?.path == auth.path { left = "the sign-in's page committed" }
            return left != nil
          }
          ctx.expect(left == nil, "\(tag): the crash card stays 3 s after the sign-in is answered", left ?? "")
          ctx.capture(w, "cards-\(tag)-crashed")
          ctx.expect(ctx.engine.contentSetting(.geolocation, origin: site, profile: .shared) == setting,
                     "\(tag): nothing kept for the site", "\(setting) before")
        }

        // The file panel: it goes with its document (another page, then the crash), and the page asks again after the first.
        do {
          let (tab, b) = try await page("/nav/a.html")
          _ = try await ctx.js(b, chooser, userGesture: true)
          try await ctx.waitUntil("\(tag): its file panel shows", timeout: 20) { !panels().isEmpty }
          let next = fixtures.url("/nav/b.html", alt: engine == .chromium)
          b.load(next)
          try await ctx.waitUntil("\(tag): the file panel goes with its document", timeout: 15) {
            panels().isEmpty && b.state.url?.path == next.path && !b.state.isLoading
          }
          try await ctx.waitForJS(b, "document.readyState === 'complete'", timeout: 10)
          _ = try await ctx.js(b, chooser, userGesture: true)
          try await ctx.waitUntil("\(tag): the next page's chooser shows the panel (the first was answered)", timeout: 20) { !panels().isEmpty }
          try await ctx.waitUntilSteady("\(tag): the file panel settled") {
            panels().isEmpty ? nil : panels().map { "\($0.frame) \($0.alphaValue)" }
          }
          captureWithPanels("file-panel-\(tag)-before-crash")
          try await killPage(tab, b)
          let gone = await ctx.poll(timeout: 5) { panels().isEmpty }
          captureWithPanels("file-panel-\(tag)-crashed")
          ctx.expect(gone, "\(tag): its file panel went with its process")
        }

        // Its sound and player: playing, then the process ends.
        do {
          var query = ["page": "crash-media-\(tag)", "mode": "video"]
          if engine == .webkit { query["src"] = "mp4" }
          let (tab, b) = try await page("/media/session.html", query)
          try await ctx.waitForJS(b, "document.readyState === 'complete'", timeout: 15)
          _ = try await ctx.js(b, "document.getElementById('play').click(), true", userGesture: true)
          try await ctx.waitUntil("\(tag): it plays, with sound", timeout: 15) {
            b.state.mediaSession?.isPlaying == true && tab.liveState.isAudible
          }
          try await self.windowAtRest(ctx, "\(tag): its row shows its sound", in: w)
          ctx.capture(w, "media-\(tag)-before-crash")
          try await killPage(tab, b)
          ctx.capture(w, "media-\(tag)-crashed")
          ctx.expect(!tab.liveState.isAudible, "\(tag): its row's sound went with its process")
          ctx.expect(b.state.mediaSession == nil && tab.liveState.mediaSession == nil, "\(tag): its player went too")
          ctx.expect(!b.state.hasVideo && !tab.liveState.hasVideo, "\(tag): and its video")
        }
      }
    }

    s.test("trouble: a page that crashed while hidden reloads in place when shown, keeping Back; a freed page is never shown as crashed",
           timeout: 150, requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Crashed hidden", tree: [("hidden", []), ("shown", []), ("freed", [])],
                                         urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html"), try ctx.fixture("/nav/c.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: tree.ws) }
      let crashStart = Date().addingTimeInterval(-1)
      ctx.onCleanup { ctx.runner.acknowledgeRendererCrashes(from: crashStart, to: Date().addingTimeInterval(25)) }
      let tab = try ctx.unwrap(UUID(uuidString: tree["hidden"]).flatMap(app.findTab), "page")
      try await ctx.clickRow(d, w, tree["hidden"])
      let b = try await ctx.readyBrowser(d, w, tree["hidden"])
      let stuck = try ctx.fixture("/stuck/index.html")
      try await load(ctx, b, stuck)
      try await ctx.clickRow(d, w, tree["shown"])
      _ = try await ctx.readyBrowser(d, w, tree["shown"])

      crash(b)
      try await ctx.waitUntil("the hidden page's renderer crashed", timeout: 10) { tab.liveState.isCrashed }
      _ = await ctx.poll(timeout: 0.5) { tab.liveState.trouble != nil }
      ctx.expect(tab.liveState.trouble == nil, "hidden: no card, it reloads when shown")
      var states: [String] = []
      try await ctx.clickRow(d, w, tree["hidden"])
      try await ctx.waitUntil("reloaded in place as it's shown", timeout: 20) {
        let now = String(describing: tab.liveState.trouble)
        if states.last != now { states.append(now) }
        return d.e2eBrowser(tabID: tree["hidden"]) === b && !b.state.isCrashed && !b.state.isLoading && b.state.url?.path == stuck.path
          && tab.liveState.trouble == nil
      }
      ctx.log("cover while it reloaded: \(states.joined(separator: " → "))")
      ctx.expect(!states.contains { $0.contains("crashed") }, "no crash card", states.joined(separator: " → "))
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 10)
      ctx.expect(tab.liveState.canGoBack, "Back still works")
      try await self.windowAtRest(ctx, "reloaded page shown", in: w)
      ctx.capture(w, "crashed-while-hidden-reloaded")

      // A page Dew freed to save memory: in place when the engine can (its renderer ends normally), else its
      // browser closes. Never a crash, never the card.
      var pageCrashes = 0
      let countCrash = app.runtime.onPageCrash
      app.runtime.onPageCrash = { reason in pageCrashes += 1; countCrash?(reason) }
      defer { app.runtime.onPageCrash = countCrash }
      let freed = try ctx.unwrap(UUID(uuidString: tree["freed"]).flatMap(app.findTab), "freed page")
      try await ctx.clickRow(d, w, tree["freed"])
      _ = try await ctx.readyBrowser(d, w, tree["freed"])
      try await ctx.clickRow(d, w, tree["shown"])
      _ = try await ctx.readyBrowser(d, w, tree["shown"])
      try await ctx.waitUntil("the page to free is hidden", timeout: 3) { !app.runtime.visibleTabIDs.contains(freed.id) }
      if app.runtime.keepsHistoryWhenFreeing {
        ctx.expect(app.runtime.discard(freed), "freed in place")
      } else {
        ctx.log("this engine frees a page by closing its browser (no Chromium patch 0009)")
        app.runtime.unload(freed)
      }
      _ = await ctx.poll(timeout: 1.5) { freed.liveState.isCrashed || freed.liveState.trouble != nil }
      ctx.expect(!freed.liveState.isCrashed && freed.liveState.trouble == nil, "freed: not crashed")
      var freedStates: [String] = []
      try await ctx.clickRow(d, w, tree["freed"])
      let back = try await ctx.readyBrowser(d, w, tree["freed"])
      try await ctx.waitUntil("loaded again", timeout: 15) {
        let now = String(describing: freed.liveState.trouble)
        if freedStates.last != now { freedStates.append(now) }
        return !back.state.isLoading && back.state.title == "Nav C"
      }
      ctx.expect(freedStates.allSatisfy { $0 == "nil" } && !freed.liveState.isCrashed, "never shown as crashed",
                 freedStates.joined(separator: " → "))
      ctx.expectEqual(pageCrashes, 0, "no page crash counted")
    }
  }
}
