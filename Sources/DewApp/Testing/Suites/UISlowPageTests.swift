#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A slow page, a page that's done when it looks done, and the error card retrying by itself. The fixture server
/// holds a page's request (`/__next?path=P&delay=ms`: the silent server),
/// never sends an image (`/hang`), and starts a server that was down (`/__comeback`). Each new state is captured in light
/// and dark.
extension UISuites {
  func addSlowPageTests(_ s: E2ESuite) {
    let web: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]

    for webKit in [false, true] {
      s.test("new page: its card keeps the theme's color until the page has drawn, a late stylesheet waited for; a page that draws nothing shows after the limit; the next load in the page isn't covered\(webKit ? " (WebKit)" : "")",
             timeout: 60, requires: web) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        if webKit { _ = try await WebKitRoutingE2ESuites.setUp(ctx, on: true) }
        let f = try ctx.unwrap(ctx.fixtures, "fixtures")
        let url = try ctx.fixture("/paint/late.html")
        ctx.onCleanup { _ = await f.get("/__next", ["path": "/paint/late.css"]) }
        let tree = try await ctx.workspace(d, "New page cover", tree: [("other", []), ("late", []), ("never", [])],
                                           urls: [try ctx.fixture("/nav/c.html"), url, url])
        @MainActor func cover() -> Bool {
          var views = w.contentView.map { [$0] } ?? []
          while let view = views.popLast() {
            if view is PrePaintCover, !view.isHiddenOrHasHiddenAncestor { return true }
            views += view.subviews
          }
          return false
        }
        /// Shows `id` with its stylesheet `delay` ms late: when its document committed and when its cover went.
        @MainActor func open(_ id: String, delay: Int) async throws -> (tab: BrowserTab, committed: Date, uncovered: Date) {
          try await ctx.clickRow(d, w, tree["other"])
          _ = try await ctx.readyBrowser(d, w, tree["other"])
          _ = await f.get("/__next", ["path": "/paint/late.css", "delay": "\(delay)"])
          let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page")
          try await ctx.clickRow(d, w, id)
          try await ctx.waitUntil("its document committed", timeout: 10, poll: 0.002) { tab.liveState.startedFirstLoad }
          let committed = Date()
          ctx.expect(cover(), "covered at its commit: it has drawn nothing")
          try await ctx.waitUntil("its cover went", timeout: 5, poll: 0.002) { !cover() }
          return (tab, committed, Date())
        }

        let late = try await open(tree["late"], delay: 700)
        let page = try ctx.unwrap(app.runtime.browser(for: late.tab), "its browser")
        ctx.expectEqual(page.pageEngine, webKit ? .webkit : .chromium, "the page's engine")
        let paint = try await ctx.waitForJS(page, "(() => { const p = performance.getEntriesByType('paint')[0]; return p && performance.timeOrigin + p.startTime; })()")
        let after = late.uncovered.timeIntervalSince1970 * 1000 - (try ctx.unwrap(paint.double, "first paint"))
        ctx.log("uncovered \(Int(after)) ms after the first paint")
        ctx.expect(after > -20, "it went no earlier than the page's first paint", "\(Int(after)) ms")
        ctx.expect(after < 400, "and soon after it", "\(Int(after)) ms")

        // The next load in the page: the page before it stays until it draws, never the cover.
        _ = await f.get("/__next", ["path": "/paint/late.css", "delay": "300"])
        let documents = late.tab.liveState.documentGeneration
        page.load(url)
        var covered = false
        try await ctx.waitUntil("another document drew", timeout: 10, poll: 0.002) {
          covered = covered || cover()
          return late.tab.liveState.documentGeneration > documents && !late.tab.liveState.isLoading
        }
        ctx.expect(!covered, "no cover on a later load")

        let never = try await open(tree["never"], delay: 6000)
        let held = never.uncovered.timeIntervalSince(never.committed)
        ctx.expect(held > 1.2 && held < 2.2, "a page with nothing drawn shows at the limit", String(format: "%.2f s", held))
      }
    }

    s.test("slow page: a server that sends nothing for 20 s: the empty page says it's still waiting, with Try Again and Stop; Stop, then Try Again loads it",
           timeout: 120, requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let f = try ctx.unwrap(ctx.fixtures, "fixtures")
      let path = "/nav/c.html"
      _ = await f.get("/__next", ["path": path, "delay": "60000"])   // the server says nothing for a minute
      ctx.onCleanup { _ = await f.get("/__next", ["path": path]) }
      let tree = try await ctx.workspace(d, "Slow page", tree: [("page", [])], urls: [try ctx.fixture(path)])
      let id = tree["page"]
      try await ctx.clickRow(d, w, id)
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page tab")
      let live = tab.liveState
      ctx.onCleanup { app.runtime.stop(tab) }
      try await ctx.waitUntil("the navigation is pending", timeout: 10) { live.navigationPendingSince != nil }
      let since = try ctx.unwrap(live.navigationPendingSince, "pending since")
      @MainActor func frame(_ name: String) -> NSRect? { E2EViewFrames.frame("\(name).\(tab.id.uuidString)", in: w) }

      let early = since.addingTimeInterval(18).timeIntervalSinceNow
      // Real timer: nothing until SlowPage.threshold, watched up to 18 s in.
      if early > 0 { _ = await ctx.poll(timeout: early) { live.slowPagePhase != .none || frame("content.slowPage") != nil } }
      ctx.expect(live.slowPagePhase == .none && frame("content.slowPage") == nil, "nothing said 18 s in")
      try await ctx.waitUntil("the empty page says it's still waiting", timeout: 10) {
        if case .waiting = live.slowPagePhase { return frame("slowPage.stop") != nil && frame("slowPage.tryAgain") != nil }
        return false
      }
      let shownAfter = Date().timeIntervalSince(since)
      ctx.metric("ui.slow_page.shown_after", shownAfter * 1000)
      ctx.expect(shownAfter >= SlowPage.threshold && shownAfter < SlowPage.threshold + 1.5, "shown at 20 s",
                 String(format: "%.2f s", shownAfter))
      ctx.expect(live.slowPagePhase.record?.inPage == true, "in the empty page area (nothing shown yet)")
      ctx.expect(live.slowPagePhase.record?.url?.path == path, "for the address waited for")
      ctx.expect(!app.toasts.visibleToasts.contains { $0.id.hasPrefix("slowPage.") }, "no toast for it")
      ctx.expect(live.loadState.isLoading && live.displaysLoading && live.displayedLoadProgress < 1,
                 "the pill and the top bar's Stop are as before: still loading", "\(live.loadState)")
      await Self.captureLightAndDark(ctx, app, w, "slow-page-waiting")

      let stop = try ctx.unwrap(frame("slowPage.stop"), "Stop")
      await E2EInput.click(at: NSPoint(x: stop.midX, y: stop.midY), in: w)
      try await ctx.waitUntil("Stop: it reads stopped, with Try Again only", timeout: 5) {
        if case .stopped = live.slowPagePhase { return live.navigationPendingSince == nil && frame("slowPage.stop") == nil && frame("slowPage.tryAgain") != nil }
        return false
      }
      ctx.expect(live.slowPageKeepsAreaEmpty, "the page area stays empty")
      await Self.captureLightAndDark(ctx, app, w, "slow-page-stopped")

      let tryAgain = try ctx.unwrap(frame("slowPage.tryAgain"), "Try Again")
      await E2EInput.click(at: NSPoint(x: tryAgain.midX, y: tryAgain.midY), in: w)
      try await ctx.waitUntil("Try Again loaded the page (the server answers now) and the message went", timeout: 10) {
        tab.title == "Nav C" && live.loadState == .loaded(nil) && live.slowPagePhase == .none && frame("content.slowPage") == nil
          && !live.slowPageKeepsAreaEmpty
      }
    }

    s.test("slow page: a link clicked on a loaded page gets nothing for 20 s: a glass toast, the page not covered; it goes when the page commits; Stop turns it into Stopped loading, which goes with the page",
           timeout: 150, requires: web.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let f = try ctx.unwrap(ctx.fixtures, "fixtures")
      ctx.onCleanup {
        _ = await f.get("/__next", ["path": "/nav/b.html"])
        _ = await f.get("/__next", ["path": "/nav/c.html"])
        app.toasts.isHovered = false
      }
      let tree = try await ctx.workspace(d, "Slow link", tree: [("page", []), ("other", [])],
                                         urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/a.html", ["n": "other"])])
      let id = tree["page"]
      try await ctx.clickRow(d, w, id)
      let b = try await ctx.readyBrowser(d, w, id)
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page tab")
      let live = tab.liveState
      ctx.onCleanup { app.runtime.stop(tab) }
      let toastID = "slowPage.\(tab.id.uuidString)"
      @MainActor func toast() -> Toast? { app.toasts.visibleToasts.first { $0.id == toastID } }

      // 1. The server answers after 25 s: the toast at 20 s, gone the moment the page commits.
      _ = await f.get("/__next", ["path": "/nav/b.html", "delay": "25000"])
      await E2EInput.click(at: try await ctx.windowPoint(for: "#to-b", handle: b), in: w)
      try await ctx.waitUntil("the link's navigation is pending", timeout: 5) { live.navigationPendingSince != nil }
      let since = try ctx.unwrap(live.navigationPendingSince, "pending since")
      try await ctx.waitUntil("the toast says it's still waiting", timeout: 25) { toast() != nil && E2EViewFrames.frame("toast.\(toastID)", in: w) != nil }
      let shownAfter = Date().timeIntervalSince(since)
      ctx.metric("ui.slow_page.toast_shown_after", shownAfter * 1000)
      ctx.expect(shownAfter >= SlowPage.threshold && shownAfter < SlowPage.threshold + 1.5, "shown at 20 s", String(format: "%.2f s", shownAfter))
      let host = try ctx.unwrap(try ctx.fixture("/nav/b.html").host(), "fixture host")
      ctx.expectEqual(toast()?.title, "Still waiting for \(host)…", "the toast's words")
      ctx.expectEqual(toast()?.action?.title, "Try Again", "Try Again")
      ctx.expectEqual(toast()?.secondaryAction?.title, "Stop", "Stop")
      ctx.expect(!live.slowPageKeepsAreaEmpty && E2EViewFrames.frame("content.slowPage.\(tab.id.uuidString)", in: w) == nil,
                 "the old page isn't covered")
      ctx.expect(tab.title == "Nav A" && b.state.url?.path == "/nav/a.html" && ctx.isDisplayed(d, w, id), "the old page still shows")
      await Self.captureLightAndDark(ctx, app, w, "slow-page-toast-waiting")   // held while it waits (sticky)
      try await ctx.waitUntil("the page commits when the server answers, and the toast goes", timeout: 10) {
        tab.title == "Nav B" && toast() == nil
      }
      ctx.expect(Date().timeIntervalSince(since) < 27, "with the page, not later")

      // 2. The server says nothing for a minute: Stop on the toast.
      _ = await f.get("/__next", ["path": "/nav/c.html", "delay": "60000"])
      try await ctx.waitForJS(b, "window.__ready === true && location.pathname === '/nav/b.html'", timeout: 10)
      await E2EInput.click(at: try await ctx.windowPoint(for: "#to-c", handle: b), in: w)
      try await ctx.waitUntil("the toast again, laid out", timeout: 25) {
        toast()?.secondaryAction != nil && E2EViewFrames.frame("toast.secondaryAction", in: w) != nil
      }
      // Hovered, the stack springs into its hover layout (`ToastStack`): the click waits for it to settle.
      let stopAtRest = try ctx.unwrap(E2EViewFrames.frame("toast.secondaryAction", in: w), "the toast's Stop")
      await E2EInput.hover(to: NSPoint(x: stopAtRest.midX, y: stopAtRest.midY), in: w)
      try await ctx.waitUntil("hovered: the stack shows Clear all", timeout: 3) { app.toasts.isHovered && app.toasts.showsClearAll }
      try await self.windowAtRest(ctx, "the toast stack in its hover layout", in: w)
      let stop = try ctx.unwrap(E2EViewFrames.frame("toast.secondaryAction", in: w), "the toast's Stop, hovered")
      await E2EInput.hover(to: NSPoint(x: stop.midX, y: stop.midY), in: w)
      await E2EInput.click(at: NSPoint(x: stop.midX, y: stop.midY), in: w)
      try await ctx.waitUntil("Stop: the toast turns into Stopped loading, with Try Again", timeout: 5) {
        toast()?.title == "Stopped loading \(host)" && toast()?.secondaryAction == nil && toast()?.action?.title == "Try Again"
      }
      @MainActor func engineState() -> String {
        let s = b.state
        return "engine loading \(s.isLoading), pending \(s.navigationPendingSince.map { "\(Int(-$0.timeIntervalSinceNow * 1000)) ms" } ?? "no")"
          + " to \(s.pendingNavigationURL?.path ?? "-"), url \(s.url?.path ?? "-"); page \(live.loadState), pending \(live.navigationPendingSince != nil)"
      }
      ctx.log("after Stop: \(engineState())")
      if !(await ctx.poll(timeout: 10) { live.navigationPendingSince == nil }) {
        ctx.expect(false, "Stop ended the navigation", engineState())
      }
      ctx.expect(tab.title == "Nav B" && b.state.url?.path == "/nav/b.html", "the page that was showing stays")
      // Held for the captures, the pointer away from it (hovered, the stack would show "Clear all").
      let content = try ctx.unwrap(w.contentView, "content view")
      await E2EInput.hover(to: NSPoint(x: content.bounds.midX, y: content.bounds.midY), in: w)
      app.toasts.update(id: toastID) { $0.sticky = true }
      try await ctx.waitUntil("the pointer off it: Clear all goes", timeout: 3) { !app.toasts.isHovered && !app.toasts.showsClearAll }
      try await self.windowAtRest(ctx, "the stopped toast at rest", in: w)
      await Self.captureLightAndDark(ctx, app, w, "slow-page-toast-stopped")
      // Still held (as a hovered toast is): another page shown in the pane takes it away, with its Try Again for this
      // page (it once stayed over the other page).
      try await ctx.clickRow(d, w, tree["other"])
      try await ctx.waitUntil("another page shows and the stopped toast went with this page", timeout: 5) {
        d.e2eActiveTabID() == tree["other"] && toast() == nil
      }
      try await ctx.clickRow(d, w, id)
      try await ctx.waitUntil("back on the page", timeout: 5) { ctx.isDisplayed(d, w, id) }
      _ = await ctx.poll(timeout: 0.5) { toast() != nil }
      ctx.expect(toast() == nil, "no stopped toast put up again")
      ctx.expect(tab.title == "Nav B", "the page that was showing stays")
    }

    s.test("loading bar: the main content is in and an image never arrives: the pill is full and the top bar shows Reload, while the engine still loads",
           timeout: 60, requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Looks done", tree: [("page", [])], urls: [try ctx.fixture("/engine/main-content.html")])
      let id = tree["page"]
      try await ctx.clickRow(d, w, id)
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page tab")
      let live = tab.liveState
      ctx.onCleanup { app.runtime.stop(tab) }
      try await ctx.waitUntil("the main content is in", timeout: 15) { live.mainContentLoadedAt != nil && tab.title == "Main content" }
      _ = await ctx.poll(timeout: 1) { live.displayedLoadProgress == 1 && !live.displaysLoading }
      let b = try ctx.unwrap(app.runtime.browser(for: tab), "browser")
      ctx.expect(b.state.isLoading && live.loadState.isLoading, "the engine still loads (the picture never arrives)", "\(live.loadState)")
      ctx.expectEqual(live.displayedLoadProgress, 1, "the pill is full")
      ctx.expect(!live.displaysLoading, "the top bar shows Reload")
      let title = try ctx.unwrap(E2EViewFrames.frame("topbar.titleBar", in: w), "title")
      await E2EInput.hover(to: NSPoint(x: title.midX, y: title.midY), in: w)
      try await ctx.waitUntil("the title's Reload shows (not Stop)", timeout: 3) {
        E2EViewFrames.frame("topbar.button.arrow.clockwise", in: w) != nil && E2EViewFrames.frame("topbar.button.xmark", in: w) == nil
      }
      await Self.captureLightAndDark(ctx, app, w, "loading-bar-looks-done")
      // Reload loads it again (it was Stop before): the main content comes back, the picture still never does.
      let reload = try ctx.unwrap(E2EViewFrames.frame("topbar.button.arrow.clockwise", in: w), "Reload")
      let generation = live.documentGeneration
      await E2EInput.click(at: NSPoint(x: reload.midX, y: reload.midY), in: w)
      try await ctx.waitUntil("Reload loaded the page again", timeout: 10) { live.documentGeneration > generation && live.mainContentLoadedAt != nil }
      ctx.expect(b.state.isLoading && !live.displaysLoading && live.displayedLoadProgress == 1, "done again once its main content is in")
    }

    s.test("error card: a page that failed retries by itself (not while hidden), keeps its card while it tries, loads once its server is back, and at once when the connection comes back",
           timeout: 120, requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let f = try ctx.unwrap(ctx.fixtures, "fixtures")
      let origin = try ctx.unwrap(f.comebackOrigin, "comeback origin")
      await f.setComeback(up: false)
      let retry = app.runtime.errorRetry
      ctx.onCleanup {
        await f.setComeback(up: false)
        if !retry.online { retry.setOnline(true) }
      }
      let url = origin.appending(path: "nav/b.html")
      let tree = try await ctx.workspace(d, "Comes back", tree: [("page", []), ("other", [])], urls: [url, try ctx.fixture("/nav/a.html")])
      let id = tree["page"]
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page tab")
      let live = tab.liveState
      try await ctx.clickRow(d, w, id)
      try await ctx.waitUntil("the error card (server down)", timeout: 15) { live.loadState.error?.code == -102 }

      // Hidden: no retry while it doesn't show.
      try await ctx.clickRow(d, w, tree["other"])
      try await ctx.waitUntil("another page shows", timeout: 5) { d.e2eActiveTabID() == tree["other"] }
      _ = await ctx.poll(timeout: 0.5) { !retry.isScheduled(tab.id) && live.navigationPendingSince == nil }
      let hiddenTries = retry.triesStarted
      // Real-time soak past the 1 s retry window.
      _ = await ctx.poll(timeout: 3) { retry.triesStarted != hiddenTries }
      ctx.expectEqual(retry.triesStarted, hiddenTries, "no retry while the page is hidden")

      // Shown: a retry 1 s later (the server still down); the card never leaves while it tries, the pill stays full. (It
      // goes when a retry commits, the page then loading as any page does.)
      var cardLeft = 0, spinner = 0, wasPending = false
      let committed = live.documentGeneration
      @MainActor func sample() -> Bool {
        if live.documentGeneration == committed {
          if live.loadState.error == nil { cardLeft += 1 }
          if live.displaysLoading || live.displayedLoadProgress < 1 { spinner += 1 }
        }
        wasPending = live.navigationPendingSince != nil
        return true
      }
      let triesBefore = retry.triesStarted
      try await ctx.clickRow(d, w, id)
      let shown = Date()
      try await ctx.waitUntil("the first retry went out and failed", timeout: 6) {
        _ = sample()
        return retry.triesStarted == triesBefore + 1 && !wasPending && retry.isScheduled(tab.id)
      }
      let firstAfter = Date().timeIntervalSince(shown)
      ctx.log(String(format: "first retry over %.2f s after showing", firstAfter))
      ctx.expect(firstAfter >= 0.9, "not before 1 s", String(format: "%.2f s", firstAfter))
      ctx.expectEqual(live.loadState.error?.code, -102, "still the card")

      // The server comes back: the next retry (5 s after the failure) loads the page.
      ctx.expect(await f.setComeback(up: true), "the server is back")
      let back = Date()
      try await ctx.waitUntil("a retry loaded the page", timeout: 8) { sample() && live.loadState == .loaded(nil) && tab.title == "Nav B" }
      let loadedAfter = Date().timeIntervalSince(back)
      ctx.metric("ui.error_card.retry_loaded_after_server_back", loadedAfter * 1000)
      ctx.expect(loadedAfter < 6, "within the 5 s gap", String(format: "%.2f s", loadedAfter))
      ctx.expectEqual(retry.triesStarted, triesBefore + 2, "two retries: 1 s, then 5 s after the first failed")
      ctx.expectEqual(cardLeft, 0, "the card never left while it tried (no flashing card)")
      ctx.expectEqual(spinner, 0, "the pill stayed full and Reload stayed while it tried (no spinner)")
      ctx.expect(!retry.tracks(tab.id), "nothing left to retry")
      ctx.capture(w, "error-card-retry-loaded")

      // Offline (as the connection monitor says): no timed retries, and none from Chromium behind the card either; the
      // connection back: a retry at once.
      await f.setComeback(up: false)
      retry.setOnline(false)
      app.runtime.navigate(tab, to: url)
      try await ctx.waitUntil("the error card again", timeout: 15) { live.loadState.error?.code == -102 }
      ctx.expect(await f.setComeback(up: true), "the server is back")
      let offlineTries = retry.triesStarted
      // Real-time soak past Chromium's 1 s and 5 s auto-reload windows.
      _ = await ctx.poll(timeout: 7) { live.loadState.error?.code != -102 || retry.triesStarted != offlineTries }
      ctx.expectEqual(live.loadState.error?.code, -102, "behind the card nothing else retried (Chromium's own retry would have, at 1 s and 5 s)")
      ctx.expectEqual(retry.triesStarted, offlineTries, "offline: no timed retry")
      let online = Date()
      retry.setOnline(true)
      try await ctx.waitUntil("the connection back: the page loads at once", timeout: 5) { live.loadState == .loaded(nil) && tab.title == "Nav B" }
      ctx.metric("ui.error_card.loaded_after_connection_back", Date().timeIntervalSince(online) * 1000)
      ctx.expectEqual(retry.triesStarted, offlineTries + 1, "one retry, right away")
    }

    s.test("error card: a page whose HTTPS server refuses its first handshakes (still starting) retries by itself, at Chrome's 1 s and 5 s, and comes to the certificate warning with Continue anyway",
           timeout: 90, requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let f = try ctx.unwrap(ctx.fixtures, "fixtures")
      let origin = try ctx.unwrap(f.startingOrigin, "the starting server (openssl made no certificate)")
      let retry = app.runtime.errorRetry
      ctx.onCleanup { await f.setStarting(ms: 0) }
      // Refusing until the first retry has failed (no clock race); then the server is up and the one 5 s after it gets
      // the certificate, as the comeback spec does.
      ctx.expect(await f.setStarting(ms: 60_000), "the server refuses handshakes")
      let url = origin.appending(path: "nav/b.html")
      let tree = try await ctx.workspace(d, "Starting", tree: [("page", [])], urls: [url])
      let tab = try ctx.unwrap(UUID(uuidString: tree["page"]).flatMap { app.library.tab(withID: $0) }, "page tab")
      let live = tab.liveState
      let triesBefore = retry.triesStarted
      try await ctx.clickRow(d, w, tree["page"])
      let refused = ErrorPageContent.NetError.sslVersionOrCipherMismatch
      try await ctx.waitUntil("the SSL card (handshake refused)", timeout: 15) { live.loadState.error?.code == refused }
      let shown = Date()
      ctx.capture(w, "error-card-starting-refused")
      // Nothing pressed from here on.
      try await ctx.waitUntil("the first retry went out and was refused", timeout: 6) {
        retry.triesStarted == triesBefore + 1 && live.navigationPendingSince == nil && retry.isScheduled(tab.id)
      }
      let firstAfter = Date().timeIntervalSince(shown)
      ctx.log(String(format: "first retry over %.2f s after the card", firstAfter))
      ctx.expect(firstAfter >= 0.9, "not before 1 s", String(format: "%.2f s", firstAfter))
      ctx.expectEqual(live.loadState.error?.code, refused, "still the SSL card")
      ctx.expect(await f.startingRefused() >= 2, "the server refused the load and the first retry")

      // The server is up: the next retry (5 s after the first failed) gets its certificate.
      await f.setStarting(ms: 0)
      let up = Date()
      try await ctx.waitUntil("the certificate warning, by itself", timeout: 8) {
        live.loadState.error.map { ErrorPageContent.NetError.certErrors.contains($0.code) } == true
      }
      let warnedAfter = Date().timeIntervalSince(up)
      ctx.log(String(format: "certificate warning %.2f s after the server was up", warnedAfter))
      ctx.expect(warnedAfter < 6, "within the 5 s gap", String(format: "%.2f s", warnedAfter))
      ctx.expectEqual(retry.triesStarted, triesBefore + 2, "two retries: 1 s (refused), then 5 s after it")
      let error = try ctx.unwrap(live.loadState.error, "the warning's error")
      let content = ErrorPageContent.make(code: error.code, url: error.failedURL, canGoBack: app.runtime.canGoBack(tab), seed: 1,
                                          noWayPast: app.runtime.certificateErrorHasNoWayPast(tab, url: error.failedURL))
      ctx.expectEqual(content?.proceed, .continueAnyway, "Continue anyway")
      ctx.expect(!retry.tracks(tab.id), "a certificate warning isn't retried")
      try await self.windowAtRest(ctx, "the warning card settled", in: w)
      ctx.capture(w, "error-card-starting-certificate-warning")
    }
  }

  /// The window in light, then dark (`<name>-light.png`, `<name>-dark.png`), back to the theme it had.
  @MainActor static func captureLightAndDark(_ ctx: E2EContext, _ app: AppState, _ w: NSWindow, _ name: String) async {
    let previous = app.preferences.colorScheme
    for scheme in [ColorSchemeSetting.light, .dark] {
      app.colorScheme = scheme
      _ = await ctx.poll(timeout: 2) { hasAppearance(w, dark: scheme == .dark) && w.contentView.map { layersAtRest(in: $0) } ?? true }
      ctx.capture(w, "\(name)-\(scheme.rawValue)")
    }
    app.colorScheme = previous
    _ = await ctx.poll(timeout: 1) { w.contentView.map { layersAtRest(in: $0) } ?? true }
  }
}
