#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// A hidden page freed in place, keeping its history and page state (Chromium patch 0009, `BrowserHandle.discard`):
/// engine-level checks in test windows. ENV-blocked on an engine without the patch. The pages are on `localhost`, not the
/// fixtures' 127.0.0.1: a site no other test page uses, so their renderer is their own.
extension EngineSuites {
  static func addDiscardTests(_ s: E2ESuite, web: Set<E2ERequirement>) {
    s.test("discard: a hidden page freed in place comes back where it was (Back, scroll, typed text), its renderer exits, no crash",
           requires: web) { ctx in
      try ctx.requirePageDiscard()
      let first = try ctx.ownSiteFixture("/nav/a.html")
      let page = try ctx.ownSiteFixture("/nav/keep.html")
      let br = try await ctx.openBrowser(first)
      br.handle.load(page)
      try await ctx.waitForOwnSiteLoad(br, page)
      // Typed (not submitted) into a field and a text area, scrolled down; then a moment for the renderer to hand the page
      // state to the browser (a second after a change on a shown page).
      try await ctx.click("#draft", in: br)
      await E2EInput.type("draft kept", in: br.window)
      try await ctx.waitForJS(br.handle, "document.getElementById('draft').value === 'draft kept'")
      try await ctx.click("#note", in: br)
      await E2EInput.type("a note", in: br.window)
      try await ctx.waitForJS(br.handle, "document.getElementById('note').value === 'a note'")
      _ = try await ctx.js(br.handle, "(document.activeElement.blur(), scrollTo(0, 1500), scrollY)")
      await ctx.sleep(2)  // real timer: the renderer hands the page state over a second after a change, unobservable here
      let pids = Set(await br.handle.rendererProcessIDs())
      try ctx.require(!pids.isEmpty, "the page's renderer")

      br.handle.setVisible(false)
      try await ctx.waitForJS(br.handle, "document.visibilityState === 'hidden'", timeout: 5)
      // What a snapshot before freeing would cost (the hidden renderer has to paint for it): data for the call.
      let snapStart = Date()
      let snapshot = await br.handle.captureSnapshot()
      ctx.metric("discard.hidden_snapshot_ms", Date().timeIntervalSince(snapStart) * 1000, unit: "ms")
      ctx.log("snapshot of the hidden page: \(snapshot.map { "\(Int($0.size.width))×\(Int($0.size.height)) pt" } ?? "none")")

      let freedAt = Date()
      ctx.expect(br.handle.discard(), "discard() frees the hidden page")
      ctx.expect(br.state.isDiscarded, "state.isDiscarded")
      ctx.expect(br.state.canGoBack, "its history stays while it's freed")
      let evalStart = Date()
      let evaluated = try? await br.handle.evaluateJavaScript("1")
      ctx.expect(evaluated == nil && Date().timeIntervalSince(evalStart) < 0.5, "evaluating on a freed page fails at once")
      ctx.expectEqual(await br.handle.rendererProcessIDs(), [], "a freed page has no renderer")
      var running = pids
      _ = await ctx.poll(timeout: 40, interval: 0.25) {
        running = running.filter(ClosedWindowMemory.isRunning)
        return running.isEmpty
      }
      ctx.metric("discard.renderer_exit_s", Date().timeIntervalSince(freedAt), unit: "s")
      ctx.expect(running.isEmpty, "its renderer exited", "\(running.count) of \(pids.count) still running")
      ctx.expect(!br.state.isCrashed && br.probe.renderTerminations.isEmpty, "a discard isn't a crash",
                 "isCrashed=\(br.state.isCrashed) terminations=\(br.probe.renderTerminations)")
      ctx.expect(br.state.isDiscarded && !br.state.isLoading, "nothing loads it again while it's hidden")

      let shownAt = Date()
      br.handle.setVisible(true)
      br.handle.activate()
      try await ctx.waitForOwnSiteLoad(br, page)
      ctx.metric("discard.reload_ms", Date().timeIntervalSince(shownAt) * 1000, unit: "ms")
      ctx.expect(!br.state.isDiscarded && !br.state.isCrashed, "shown: loaded again, no crash state")
      ctx.expectEqual(try await ctx.js(br.handle, "window.__result.wasDiscarded").bool, true, "document.wasDiscarded")
      var scrollY = 0.0
      _ = await ctx.poll(timeout: 5) {
        scrollY = (try? await ctx.js(br.handle, "scrollY"))?.double ?? 0
        return scrollY > 1400
      }
      ctx.expect(scrollY > 1400, "back at its scroll position", "scrollY=\(scrollY)")
      ctx.expectEqual(try await ctx.js(br.handle, "document.getElementById('draft').value").string, "draft kept", "the typed field is back")
      ctx.expectEqual(try await ctx.js(br.handle, "document.getElementById('note').value").string, "a note", "the text area is back")
      let reloadedPIDs = Set(await br.handle.rendererProcessIDs())
      ctx.expect(!reloadedPIDs.isEmpty && reloadedPIDs.isDisjoint(with: pids), "it runs in a new renderer", "\(reloadedPIDs)")
      ctx.expect(br.state.canGoBack, "Back is there")
      br.handle.goBack()
      try await ctx.waitForOwnSiteLoad(br, first)
      ctx.expect(br.state.canGoForward, "and Forward")
      ctx.expect(br.probe.renderTerminations.isEmpty, "no renderer termination reported")
    }

    // Its renderer can't exit (another page uses it): content swaps in an empty document there instead. What that
    // document reports must not replace the page state saved for the entry (the renderer sends it 5 s after a change on
    // a hidden page, hence the wait).
    s.test("discard: a page sharing its renderer with a live page comes back where it was", requires: web) { ctx in
      try ctx.requirePageDiscard()
      let page = try ctx.ownSiteFixture("/nav/keep.html")
      let br = try await ctx.openBrowser(page, waitForLoad: false)
      try await ctx.waitForOwnSiteLoad(br, page)
      var children: [E2EBrowser] = []
      br.probe.onChild = { c in children.append(ctx.adoptChild(c, name: "sharer")) }
      _ = try await ctx.js(br.handle, "(window.open(location.href + '?sharer=1', 'sharer', 'width=480,height=360'), true)", userGesture: true)
      try await ctx.waitUntil("the page it opened", timeout: 10) { !children.isEmpty }
      let sharer = children[0]
      try await ctx.waitUntil("the page it opened loads", timeout: 10) { !sharer.state.isLoading && sharer.state.url != nil }
      try await ctx.env.ensureForeground(br.window)
      let pids = Set(await br.handle.rendererProcessIDs())
      let shared = !pids.isDisjoint(with: Set(await sharer.handle.rendererProcessIDs()))
      ctx.metric("discard.shared_renderer", shared ? 1 : 0, unit: "bool")
      if !shared { try ctx.envBlocked("the two pages got separate renderers") }
      try await ctx.click("#draft", in: br)
      await E2EInput.type("shared draft", in: br.window)
      _ = try await ctx.js(br.handle, "(document.activeElement.blur(), scrollTo(0, 1200), scrollY)")
      await ctx.sleep(2)  // real timer: the renderer hands the page state over a second after a change, unobservable here
      br.handle.setVisible(false)
      try await ctx.waitForJS(br.handle, "document.visibilityState === 'hidden'", timeout: 5)
      try ctx.require(br.handle.discard(), "freed")
      // Past the 5 s after which the renderer reports the empty document's state: the renderer stays, the page freed.
      _ = await ctx.poll(timeout: 7) { !pids.allSatisfy(ClosedWindowMemory.isRunning) || !br.state.isDiscarded || br.state.isLoading }
      ctx.expect(pids.allSatisfy(ClosedWindowMemory.isRunning), "the renderer stays for the live page")
      ctx.expect(br.state.isDiscarded && !br.state.isLoading, "still freed: the empty document it got there isn't a load")
      ctx.expectEqual(try await ctx.js(sharer.handle, "1 + 1").double, 2, "the live page is unaffected")
      br.handle.setVisible(true)
      br.handle.activate()
      try await ctx.waitForOwnSiteLoad(br, page)
      var scrollY = 0.0
      _ = await ctx.poll(timeout: 5) {
        scrollY = (try? await ctx.js(br.handle, "scrollY"))?.double ?? 0
        return scrollY > 1100
      }
      ctx.expect(scrollY > 1100, "back at its scroll position", "scrollY=\(scrollY)")
      ctx.expectEqual(try await ctx.js(br.handle, "document.getElementById('draft').value").string, "shared draft", "the typed field is back")
      ctx.expect(br.probe.renderTerminations.isEmpty && !br.state.isCrashed, "no crash state")
    }

    s.test("discard: 5 free/show cycles, then a freed page closes cleanly", requires: web) { ctx in
      try ctx.requirePageDiscard()
      let page = try ctx.ownSiteFixture("/nav/keep.html")
      let br = try await ctx.openBrowser(page, waitForLoad: false)
      try await ctx.waitForOwnSiteLoad(br, page)
      var reloads: [Double] = []
      for cycle in 1...5 {
        br.handle.setVisible(false)
        try await ctx.waitForJS(br.handle, "document.visibilityState === 'hidden'", timeout: 5)
        try ctx.require(br.handle.discard(), "cycle \(cycle): freed")
        _ = await ctx.poll(timeout: 0.5) { !br.state.isDiscarded || br.state.isLoading }
        ctx.expect(br.state.isDiscarded && !br.state.isLoading, "cycle \(cycle): nothing loads it again while it's hidden")
        let shownAt = Date()
        br.handle.setVisible(true)
        br.handle.activate()
        try await ctx.waitForOwnSiteLoad(br, page)
        reloads.append(Date().timeIntervalSince(shownAt) * 1000)
        ctx.expectEqual(try await ctx.js(br.handle, "window.__result.wasDiscarded").bool, true, "cycle \(cycle): loaded again after a discard")
      }
      ctx.metric("discard.cycle_reload_ms", samples: reloads, unit: "ms")
      br.handle.setVisible(false)
      try await ctx.waitForJS(br.handle, "document.visibilityState === 'hidden'", timeout: 5)
      try ctx.require(br.handle.discard(), "freed once more")
      br.handle.close(force: true)
      try await ctx.waitUntil("browserDidClose", timeout: 5) { br.probe.closed == 1 }
      ctx.expect(br.probe.renderTerminations.isEmpty && !br.state.isCrashed, "no crash state at any point")
    }

    s.test("discard: the page's colors, its user agent override and evaluate come back; a shown page is never freed",
           requires: web) { ctx in
      try ctx.requirePageDiscard()
      let red = try ctx.ownSiteFixture("/theme/red.html")
      let br = try await ctx.openBrowser(nil)
      let agent = "DewDiscardProbe/1.0"
      await withCheckedContinuation { c in br.handle.setUserAgentOverride(UserAgentOverride(userAgent: agent)) { c.resume() } }
      br.handle.load(red)
      try await ctx.waitForOwnSiteLoad(br, red)
      func isRed(_ c: RGBA?) -> Bool { c.map { $0.r > 0.85 && $0.g < 0.2 && $0.b < 0.2 } ?? false }
      try await ctx.waitUntil("theme color and sampled top red", timeout: 10) {
        isRed(br.state.themeColor) && br.state.topEdgeSampled && isRed(br.state.pageTopColor)
      }
      ctx.expectEqual(try await ctx.js(br.handle, "navigator.userAgent").string, agent, "user agent override")
      ctx.expect(!br.handle.discard() && !br.state.isDiscarded, "a shown page is never freed")
      let serial = br.state.topEdgeSample?.serial ?? 0

      br.handle.setVisible(false)
      try await ctx.waitForJS(br.handle, "document.visibilityState === 'hidden'", timeout: 5)
      try ctx.require(br.handle.discard(), "freed")
      _ = await ctx.poll(timeout: 1) { !br.state.isDiscarded || br.state.isLoading }
      ctx.expect(br.state.isDiscarded && !br.state.isLoading, "nothing loads it again while it's hidden")
      br.handle.setVisible(true)
      br.handle.activate()
      try await ctx.waitForOwnSiteLoad(br, red)
      try await ctx.waitUntil("a new top sample of the reloaded page, red", timeout: 10) {
        (br.state.topEdgeSample?.serial ?? 0) > serial && isRed(br.state.pageTopColor) && isRed(br.state.themeColor)
      }
      ctx.expectEqual(try await ctx.js(br.handle, "navigator.userAgent").string, agent, "the user agent override holds (the page's DevTools session)")
      ctx.expectEqual(try await ctx.js(br.handle, "document.wasDiscarded").bool, true, "loaded again after a discard")
      let (result, error) = await DewEngineBootstrap.devTools(br.handle, method: "Runtime.evaluate",
                                                                params: #"{"expression":"6*7","returnByValue":true}"#)
      ctx.expect(error == nil && (result ?? "").contains("42"), "CDP on the page's session", "\(result ?? "") \(error ?? "")")
    }

    // Chrome's own discards (an extension's chrome.tabs.discard) would bypass Dew's choice and its visibility check,
    // which could leave a shown page blank. Patch 0009 turns them off (--embedder-page-discards).
    s.test("discard: an extension's chrome.tabs.discard is refused, for a shown and for a hidden page", requires: web) { ctx in
      try ctx.requirePageDiscard()
      _ = try? await ctx.probeExtension()
      let page = try ctx.ownSiteFixture("/nav/keep.html")
      let br = try await ctx.openBrowser(page, waitForLoad: false)
      try await ctx.waitForOwnSiteLoad(br, page)
      try await ctx.waitForJS(br.handle, "document.documentElement.getAttribute('data-dewprobe') === 'cs-ran'", timeout: 10)
      let loadedAt = try await ctx.js(br.handle, "window.__result.loadedAt").double
      @MainActor func askToDiscard(_ which: String) async throws {
        _ = try await ctx.js(br.handle, "(document.documentElement.removeAttribute('data-dewprobe-discard'), window.postMessage({type: 'dewprobe-request', what: 'discard-tab'}, '*'), true)")
        let answer = try await ctx.waitForJS(br.handle, "(a => a && JSON.parse(a))(document.documentElement.getAttribute('data-dewprobe-discard'))", timeout: 10)
        ctx.log("\(which): chrome.tabs.discard → \(answer.brief())")
        ctx.expect(answer["error"].string != nil && answer["discarded"] != .bool(true), "\(which): refused", answer.brief())
        _ = await ctx.poll(timeout: 1) { br.state.isDiscarded }
        ctx.expect(!br.state.isDiscarded, "\(which): not freed")
        ctx.expectEqual(try await ctx.js(br.handle, "window.__result.loadedAt").double, loadedAt, "\(which): the same document")
      }
      try await askToDiscard("shown")
      br.handle.setVisible(false)
      try await ctx.waitForJS(br.handle, "document.visibilityState === 'hidden'", timeout: 5)
      try await askToDiscard("hidden")
      br.handle.setVisible(true)
      br.handle.activate()
      try await ctx.waitForJS(br.handle, "document.visibilityState === 'visible'", timeout: 5)
      ctx.expectEqual(try await ctx.js(br.handle, "window.__result.loadedAt").double, loadedAt, "shown again without a reload")
    }

    // Loading again can start before the new document commits: the top must not be measured on the empty document
    // left in a shared renderer. Hidden longer than a measurement is kept (60 s; 2 s here by the engine's
    // test setting, and past the 5 s a fresh one stands), shown again, the page wants a new one at once; its server
    // answers 4 s later.
    s.test("discard: while a freed page loads again slowly, nothing is measured from the empty document; its colors come back",
           timeout: 90, requires: web) { ctx in
      try ctx.requirePageDiscard()
      let f = try ctx.unwrap(ctx.fixtures, "fixtures")
      let red = try ctx.ownSiteFixture("/theme?meta=ff0000&top=ff0000&bg=ffffff&title=Red")
      let br = try await ctx.openBrowser(red, waitForLoad: false)
      try await ctx.waitForOwnSiteLoad(br, red)
      var children: [E2EBrowser] = []
      br.probe.onChild = { c in children.append(ctx.adoptChild(c, name: "sharer")) }
      _ = try await ctx.js(br.handle, "(window.open(location.href + '&sharer=1', 'sharer', 'width=480,height=360'), true)", userGesture: true)
      try await ctx.waitUntil("the page it opened loads", timeout: 10) {
        !children.isEmpty && !children[0].state.isLoading && children[0].state.url != nil
      }
      try await ctx.env.ensureForeground(br.window)
      let pids = Set(await br.handle.rendererProcessIDs())
      if pids.isDisjoint(with: Set(await children[0].handle.rendererProcessIDs())) { try ctx.envBlocked("the two pages got separate renderers") }
      func isRed(_ c: RGBA?) -> Bool { c.map { $0.r > 0.85 && $0.g < 0.2 && $0.b < 0.2 } ?? false }
      try await ctx.waitUntil("the page's top is measured red", timeout: 10) {
        isRed(br.state.themeColor) && br.state.topEdgeSampled && isRed(br.state.pageTopColor)
      }
      br.handle.setVisible(false)
      try await ctx.waitForJS(br.handle, "document.visibilityState === 'hidden'", timeout: 5)
      try ctx.require(br.handle.discard(), "freed")
      // Past both times a measurement still stands when the page shows again, so showing it asks for a new one: the
      // reuse window (60 s in use, 2 s here) and a top measured under 5 s ago (`kTopSampleDynamicRefresh`, which
      // `acceptedMeasurementStandsForShow` keeps). At 3 s the second could still stand, the show would ask for nothing,
      // and "nothing is measured before the commit" would pass with nothing to catch.
      setenv("DEW_ENGINE_TOP_SAMPLE_REUSE_FOR", "2", 1)
      ctx.onCleanup { unsetenv("DEW_ENGINE_TOP_SAMPLE_REUSE_FOR") }
      await ctx.sleep(6)  // real timer: past both windows above
      _ = await f.get("/__next", ["path": "/theme", "delay": "4000"])
      let serial = br.state.topEdgeSample?.serial ?? 0
      br.handle.setVisible(true)
      br.handle.activate()
      var measured = false, otherColor: RGBA?
      let shownAt = Date()
      _ = await ctx.poll(timeout: 3.5, interval: 0.05) {
        if (br.state.topEdgeSample?.serial ?? 0) > serial { measured = true }
        if let c = br.state.pageTopColor, !isRed(c) { otherColor = c }
        if let c = br.state.themeColor, !isRed(c) { otherColor = c }
        return measured || otherColor != nil
      }
      ctx.expect(!measured, "nothing is measured before the page's new document commits")
      ctx.expect(otherColor == nil, "Magic's colors never take the empty document's", otherColor?.hex ?? "")
      try await ctx.waitForOwnSiteLoad(br, red)
      ctx.metric("discard.slow_restore_ms", Date().timeIntervalSince(shownAt) * 1000, unit: "ms")
      try await ctx.waitUntil("a new measurement of the loaded page, red", timeout: 10) {
        (br.state.topEdgeSample?.serial ?? 0) > serial && isRed(br.state.pageTopColor) && isRed(br.state.themeColor)
      }
    }

    // A page that had failed to load must not keep its error over the page that loaded when it's shown again.
    s.test("discard: a page that failed to load, freed and shown once its server answers, loads without the old error",
           requires: web) { ctx in
      try ctx.requirePageDiscard()
      let f = try ctx.unwrap(ctx.fixtures, "fixtures")
      // A URL of its own: an earlier test's copy of the page in the HTTP cache would load without asking the server.
      let page = try ctx.ownSiteFixture("/nav/keep.html", ["fresh": UUID().uuidString])
      let br = try await ctx.openBrowser(nil)
      // Chromium tries a request again on another kept-alive connection when one drops: enough failures for all of them.
      _ = await f.get("/__next", ["path": "/nav/keep.html", "fail": "1", "count": "20"])
      br.handle.load(page)
      try await ctx.waitUntil("the load fails", timeout: 15) { br.state.lastError != nil && !br.state.isLoading }
      ctx.log("failed: \(br.state.lastError.map { "\($0.code) \($0.description)" } ?? "")")
      _ = await f.get("/__next", ["path": "/nav/keep.html"])
      br.handle.setVisible(false)
      _ = await ctx.poll(timeout: 1) { (try? await ctx.js(br.handle, "document.visibilityState"))?.string == "hidden" }
      try ctx.require(br.handle.discard(), "freed")
      let shownAt = br.probe.stateEvents.count
      br.handle.setVisible(true)
      br.handle.activate()
      try await ctx.waitForOwnSiteLoad(br, page)
      ctx.expect(br.state.lastError == nil, "the old error is gone", br.state.lastError.map { "\($0.code)" } ?? "")
      // The old error going must not read as a load that ended (TabRuntime's onDocumentLoaded) before the
      // page loads again: no report of "not freed, not loading, no error" before the first one that's loading.
      let reports = br.probe.stateEvents.dropFirst(shownAt)
      let loadingAt = reports.firstIndex { $0.state.isLoading } ?? reports.endIndex
      let early = reports[..<loadingAt].filter { $0.fields.contains(.loading) && !$0.state.isDiscarded && $0.state.lastError == nil }
      ctx.expect(loadingAt != reports.endIndex && early.isEmpty, "no load ended before it loads again", "\(early.count) early report(s)")
      ctx.expectEqual(try await ctx.js(br.handle, "document.wasDiscarded").bool, true, "loaded again after the discard")
    }

    s.test("discard: a page with DevTools open comes back, DevTools still open", requires: web) { ctx in
      try ctx.requirePageDiscard()
      let page = try ctx.ownSiteFixture("/nav/keep.html")
      let br = try await ctx.openBrowser(page, waitForLoad: false)
      try await ctx.waitForOwnSiteLoad(br, page)
      DewEngineBootstrap.setDevToolsDockSide(br.handle, "undocked")   // its own window, with an engine that docks it too
      let before = Set(NSApp.windows.map(ObjectIdentifier.init))
      br.handle.showDevTools()
      let opened = await ctx.poll(timeout: 8) { NSApp.windows.contains { !before.contains(ObjectIdentifier($0)) && $0.isVisible } }
      if !opened { try ctx.envBlocked("no DevTools window appeared") }
      let devTools = NSApp.windows.filter { !before.contains(ObjectIdentifier($0)) }
      try await ctx.env.ensureForeground(br.window)
      br.handle.setVisible(false)
      try await ctx.waitForJS(br.handle, "document.visibilityState === 'hidden'", timeout: 5)
      let freed = br.handle.discard()
      ctx.log("discard with DevTools open: \(freed ? "freed" : "refused")")
      _ = await ctx.poll(timeout: 1) { br.state.isDiscarded != freed || br.state.isLoading }
      ctx.expect(br.state.isDiscarded == freed && !br.state.isLoading, "nothing loads it again while it's hidden")
      br.handle.setVisible(true)
      br.handle.activate()
      try await ctx.waitForOwnSiteLoad(br, page)
      ctx.expectEqual(try await ctx.js(br.handle, "1 + 1").double, 2, "the page answers")
      if freed { ctx.expectEqual(try await ctx.js(br.handle, "window.__result.wasDiscarded").bool, true, "loaded again after a discard") }
      ctx.expect(devTools.contains { $0.isVisible }, "DevTools still open")
      ctx.expect(br.probe.renderTerminations.isEmpty && !br.state.isCrashed, "no crash state")
    }
  }
}

extension E2EContext {
  /// The engine frees pages in place (patch 0009); ENV otherwise.
  func requirePageDiscard() throws {
    if runner.engineIsMock { try skip("mock engine") }
    if !engine.canDiscardPages { try envBlocked("this engine can't free pages in place (no Chromium patch 0009)") }
  }

  /// A fixture on `localhost`: a site of its own (the fixtures are on 127.0.0.1).
  func ownSiteFixture(_ path: String, _ query: [String: String] = [:]) throws -> URL {
    let url = try fixture(path, query)
    var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)!
    comps.host = "localhost"
    return comps.url!
  }

  /// `waitForLoad` for an `ownSiteFixture` page: loaded, not freed, and the fixture ready.
  func waitForOwnSiteLoad(_ b: E2EBrowser, _ url: URL, timeout: TimeInterval = 20) async throws {
    try await waitUntil("load \(url.path) finished", timeout: timeout) {
      let s = b.handle.state
      return !s.isLoading && !s.isDiscarded && s.url?.path == url.path
    }
    try await waitForJS(b.handle, "window.__ready === true", timeout: 10)
  }
}
