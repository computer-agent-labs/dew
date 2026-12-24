#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

private final class Count { var n = 0 }

@MainActor private final class Held {
  var chooser: (any DeviceChooserRequest)?
  var question: (any FileAccessQuestion)?
  var closed: [String] = []
}

@MainActor private final class Requests {
  var asked: [(String, Bool)] = []
  var popups: [any BrowserHandle] = []
  var accept = false
}

/// Contract-level E2E of the Chromium engine (BrowserEngine/BrowserHandle/delegates) in dedicated test windows,
/// driven with real synthetic input and asserted via page state (window.__result), delegate callbacks and the
/// fixture server.
final class EngineSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("engine") { s in
      s.summary = "Chromium engine contract: navigation, state, popups+opener, PiP, Document PiP, media permissions, WebRTC/canvas/WebGL, downloads, dialogs, find, zoom, focus, keys, extensions, crash recovery."
      s.setUp = { sc in
        let probe = E2EEngineProbe(downloadDirectory: sc.runner.outputDirectory.appendingPathComponent("downloads", isDirectory: true))
        probe.forward = sc.runner.engine.delegate
        sc.storage["previousDelegate"] = sc.runner.engine.delegate as AnyObject?
        sc.runner.engine.delegate = probe
        sc.storage["engineProbe"] = probe
      }
      s.tearDown = { sc in
        sc.runner.engine.delegate = sc.storage["previousDelegate"] as? any BrowserEngineDelegate
      }
      let web: Set<E2ERequirement> = [.realEngine, .fixtures]

      // MARK: Boot
      s.test("boot: Chromium engine is running (not the mock fallback)") { ctx in
        if ctx.runner.options.mockEngine { try ctx.skip("--mock-engine requested") }
        ctx.expect(!ctx.runner.engineIsMock, "real engine started", "DewEngineBootstrap.start returned nil → MockBrowserEngine")
        ctx.expect(ctx.engine.versionDescription.contains("Chromium") || ctx.engine.versionDescription.contains("CEF"),
                   "version mentions Chromium/CEF", ctx.engine.versionDescription)
        ctx.log("engine: \(ctx.engine.versionDescription)")
        let snap = E2EProcess.snapshot()
        ctx.metric("boot.helpers", Double(snap.helperCount), unit: "count")
        ctx.metric("boot.rss_mb", Double(snap.residentBytes) / 1_048_576, unit: "MB")
      }

      // "High refresh rate" (Chromium patch 0027): a page's own frames (rAF) at the display's rate while plugged in and at
      // 60 on battery with "When plugged in", switched on the open page without a reload. The power source is the
      // measurement override (`HighRefreshRateWatch.setForcedOnBattery`): a test Mac can't be unplugged. Needs a display
      // faster than 60 Hz (ProMotion, or a virtual 120 Hz one) and an engine with the patch; ENV otherwise.
      s.test("frame rate: High refresh rate When plugged in: 120 plugged in, 60 on battery, live (patch 0027)", requires: web) { ctx in
        guard DewEngineBootstrap.mainFrameRateIsLive else {
          try ctx.envBlocked("engine without Chromium patch 0027 (no dew_main_frame_full_rate_v1): the rate is chosen at launch")
        }
        let watch = try ctx.unwrap(HighRefreshRateWatch.shared, "the High refresh rate watch")
        let br = try await ctx.openBrowser(try ctx.fixture("/engine/basic.html", ["via": "hz"]))
        ctx.onCleanup { br.handle.close(force: true); br.host.close() }
        let hz = (br.window.screen ?? NSScreen.main)?.maximumFramesPerSecond ?? 60
        guard hz >= 100 else { try ctx.envBlocked("the display runs at \(hz) Hz: 60 and full rate look the same") }
        let saved = (watch.mode, watch.forcedOnBattery)
        ctx.onCleanup { watch.setMode(saved.0); watch.setForcedOnBattery(saved.1) }
        _ = try await ctx.js(br.handle, "(window.__hzMark = 'same document', true)")
        @MainActor func rate() async throws -> Double {
          await ctx.sleep(0.3)  // the change reaches the renderer, and its next frame
          return try await ctx.js(br.handle, """
            (async () => await new Promise(done => {
              let frames = 0; const t0 = performance.now();
              function frame(t) { frames++; if (t - t0 < 1500) requestAnimationFrame(frame); else done(frames * 1000 / (t - t0)); }
              requestAnimationFrame(frame);
            }))()
            """, timeout: 10).double ?? 0
        }
        ctx.expect(watch.setMode(.pluggedIn), "the choice applies now")
        ctx.expect(watch.setForcedOnBattery(false), "plugged in applies now")
        let pluggedIn = try await rate()
        watch.setForcedOnBattery(true)
        let onBattery = try await rate()
        watch.setForcedOnBattery(false)
        let back = try await rate()
        watch.setMode(.off)
        let off = try await rate()
        ctx.metric("hz.display", Double(hz), unit: "Hz")
        ctx.metric("hz.raf_plugged_in", pluggedIn, unit: "fps")
        ctx.metric("hz.raf_on_battery", onBattery, unit: "fps")
        ctx.metric("hz.raf_plugged_in_again", back, unit: "fps")
        ctx.metric("hz.raf_off", off, unit: "fps")
        ctx.expect(pluggedIn > 90, "plugged in: rAF at the display's rate", "\(pluggedIn) fps")
        ctx.expect(onBattery > 50 && onBattery < 70, "on battery: rAF at 60", "\(onBattery) fps")
        ctx.expect(back > 90, "plugged in again: back to the display's rate", "\(back) fps")
        ctx.expect(off > 50 && off < 70, "Off: rAF at 60", "\(off) fps")
        let mark = try await ctx.js(br.handle, "window.__hzMark || ''").string
        ctx.expectEqual(mark, "same document", "switched without a reload")
        // On battery, the page goes to another site: a new renderer, which takes the rate of now (60) at its frame's
        // attach, not the one the page was made with (extra_info, plugged in at launch).
        watch.setMode(.pluggedIn)
        watch.setForcedOnBattery(true)
        var other = try ctx.unwrap(URLComponents(url: try ctx.fixture("/engine/basic.html", ["via": "hz-site"]), resolvingAgainstBaseURL: false),
                                   "the fixture's address")
        other.host = "localhost"  // a site of its own (the fixtures are on 127.0.0.1)
        br.handle.load(try ctx.unwrap(other.url, "the other site's address"))
        var host = ""
        _ = await ctx.poll(timeout: 10, interval: 0.2) {
          host = (try? await ctx.js(br.handle, "location.hostname").string) ?? ""
          return host == "localhost"
        }
        ctx.expectEqual(host, "localhost", "the other site loaded")
        let otherSite = try await rate()
        ctx.metric("hz.raf_other_site_on_battery", otherSite, unit: "fps")
        ctx.expect(otherSite > 50 && otherSite < 70, "another site on battery: rAF at 60", "\(otherSite) fps")
      }

      // "High refresh rate" on any engine: the launch's choice (`EnginePreferences.launchFeatures`, from the power source
      // of that moment; `--power-source` stands in for it here) is on the browser's command line. With patch 0027 the
      // engine always adds the throttle and each renderer lifts it while pages are at full rate. Without it (the 156
      // release engine) the throttle is there exactly when pages started at 60, and a change (the choice or the power
      // source) waits for a restart: the rate stays as launched, nothing is sent and nothing breaks.
      s.test("frame rate: High refresh rate is chosen at launch from the power source; without patch 0027 it holds until a restart", requires: web) { ctx in
        let watch = try ctx.unwrap(HighRefreshRateWatch.shared, "the High refresh rate watch")
        let features = (DewEngineBootstrap.chromiumSwitch("enable-features") ?? "").split(separator: ",").map(String.init)
        let throttled = features.contains(EnginePreferences.throttleTo60HzFeature)
        let live = DewEngineBootstrap.mainFrameRateIsLive
        let started = watch.pagesAtFullRate
        ctx.metric("hz.live", live ? 1 : 0, unit: "bool")
        ctx.metric("hz.started_full_rate", started ? 1 : 0, unit: "bool")
        ctx.metric("hz.launch_on_battery", watch.onBattery.map { $0 ? 1 : 0 } ?? -1, unit: "bool")
        ctx.expectEqual(started, watch.mode.pagesAtFullRate(onBattery: watch.onBattery), "the launch follows the choice and the power source")
        if live {
          ctx.expect(throttled, "patch 0027: the throttle is always on (each renderer lifts it)", features.joined(separator: ","))
          return
        }
        ctx.expectEqual(throttled, !started, "no patch 0027: the throttle is on exactly when pages start at 60")
        let br = try await ctx.openBrowser(try ctx.fixture("/engine/basic.html", ["via": "hz-launch"]))
        ctx.onCleanup { br.handle.close(force: true); br.host.close() }
        @MainActor func rate() async throws -> Double {
          await ctx.sleep(0.3)  // the change reaches the renderer, and its next frame
          return try await ctx.js(br.handle, """
            (async () => await new Promise(done => {
              let frames = 0; const t0 = performance.now();
              function frame(t) { frames++; if (t - t0 < 1500) requestAnimationFrame(frame); else done(frames * 1000 / (t - t0)); }
              requestAnimationFrame(frame);
            }))()
            """, timeout: 10).double ?? 0
        }
        let before = try await rate()
        let saved = (watch.mode, watch.forcedOnBattery)
        ctx.onCleanup { watch.setMode(saved.0); watch.setForcedOnBattery(saved.1) }
        // The other rate, both ways a person can ask for it: the choice, then the power source.
        ctx.expect(!watch.setMode(started ? .off : .on), "the choice waits for a restart")
        watch.setMode(.pluggedIn)
        ctx.expect(!watch.setForcedOnBattery(started), "When plugged in: the power source waits for a restart too")
        ctx.expectEqual(watch.pagesAtFullRate, started, "the engine was told nothing")
        let after = try await rate()
        ctx.metric("hz.raf_launch", before, unit: "fps")
        ctx.metric("hz.raf_after_change", after, unit: "fps")
        let hz = (br.window.screen ?? NSScreen.main)?.maximumFramesPerSecond ?? 60
        ctx.metric("hz.display", Double(hz), unit: "Hz")
        if hz >= 100 {
          ctx.expect(started ? before > 90 : (before > 50 && before < 70), "rAF as launched", "\(before) fps")
          ctx.expect(started ? after > 90 : (after > 50 && after < 70), "rAF still as launched after the change", "\(after) fps")
        }
      }

      s.test("input: 12 consecutive real clicks all reach the page (hit-test diagnostics)", requires: web) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/focus/editable.html"))
        let targets = ["#button", "#plain", "#checkbox", "#button", "#plain", "#text", "#button", "#plain", "#ce", "#button", "#plain", "#textarea"]
        var reached = 0
        for (i, sel) in targets.enumerated() {
          let p = try await ctx.windowPoint(for: sel, in: br)
          let hit = br.window.contentView?.hitTest(br.window.contentView!.convert(p, from: nil))
          let before = (try? await ctx.js(br.handle, "window.__last_mousedown ? window.__last_mousedown.t : -1"))?.double ?? -1
          await E2EInput.click(at: p, in: br.window)
          let ok = await ctx.poll(timeout: 1.0, interval: 0.03) {
            ((try? await ctx.js(br.handle, "window.__last_mousedown ? window.__last_mousedown.t : -1"))?.double ?? -1) > before
          }
          if ok { reached += 1 }
          ctx.log("click \(i) \(sel): \(ok ? "reached" : "LOST") hitTest=\(hit.map { String(describing: type(of: $0)) } ?? "nil") key=\(NSApp.keyWindow === br.window) firstResponder=\(br.window.firstResponder.map { String(describing: type(of: $0)) } ?? "nil")")
          await ctx.sleep(0.25)  // a pause between clicks
        }
        ctx.metric("input.clicks_reached", Double(reached), unit: "count")
        ctx.expectEqual(reached, targets.count, "every click reached the page")
      }

      s.test("input: first click right after a page loads reaches it (fresh browser ×5)", requires: web) { ctx in
        var reached = 0
        for i in 0..<5 {
          let br = try await ctx.openBrowser(try ctx.fixture("/focus/editable.html", ["i": "\(i)"]))
          let p = try await ctx.windowPoint(for: "#button", in: br)
          await E2EInput.click(at: p, in: br.window)
          let ok = await ctx.poll(timeout: 1.0, interval: 0.03) { (try? await ctx.js(br.handle, "!!window.__last_mousedown").bool) == true }
          if ok { reached += 1 }
          ctx.log("fresh browser \(i): first click \(ok ? "reached" : "LOST")")
          br.handle.close(force: true)
          br.host.close()
        }
        ctx.metric("input.first_clicks_reached", Double(reached), unit: "of 5")
        ctx.expectEqual(reached, 5, "the first click after load reaches the page every time")
      }

      s.test("clipboard: a page's copy stays in this app in background mode", requires: web) { ctx in
        guard E2EBackground.enabled else { try ctx.skip("background mode only") }
        let system = try ctx.unwrap(E2EBackground.systemClipboard, "the Mac's clipboard")
        let changes = system.changeCount
        let text = "e2e-\(UUID().uuidString)"
        NSPasteboard.general.clearContents()
        let br = try await ctx.openBrowser(try ctx.fixture("/focus/editable.html", ["via": "clipboard"]))
        ctx.onCleanup { br.handle.close(force: true); br.host.close() }
        // Chromium lets a page's script write the clipboard only with a gesture and the page focused
        // (`ClipboardCommands::CanWriteClipboard`), and an app that's never in front has no focused page. Focus emulation
        // gives the page its focus without a key window, as `dew click` does for a page behind another (`DewCommands.wake`).
        _ = try await br.handle.devToolsMethod("Emulation.setFocusEmulationEnabled", params: ["enabled": true])
        let focused = try await ctx.js(br.handle, "document.hasFocus()").bool
        ctx.expect(focused == true, "the page has its focus")
        let copied = try await ctx.js(br.handle, """
          (() => { const t = document.createElement('textarea'); t.value = '\(text)'; document.body.append(t); t.select(); return document.execCommand('copy') })()
          """, userGesture: true).bool
        ctx.expect(copied == true, "the page's copy command ran")
        try await ctx.waitUntil("the page's text is on this app's clipboard", timeout: 3) { NSPasteboard.general.string(forType: .string) == text }
        ctx.expectEqual(system.changeCount, changes, "the Mac's clipboard wasn't written to")
      }

      // MARK: Navigation & state
      s.test("nav: load, title/url/loading state, back/forward/reload, history, same-document", requires: web) { ctx in
        let f = ctx.fixtures!
        await f.resetHits()
        let a = try ctx.fixture("/nav/a.html"), b = try ctx.fixture("/nav/b.html")
        let br = try await ctx.openBrowser(a)
        try await ctx.step("A loaded") {
          ctx.expectEqual(br.state.title, "Nav A", "title")
          ctx.expectEqual(br.state.url?.path, "/nav/a.html", "committed url")
          ctx.expect(!br.state.isLoading && br.state.progress >= 0.99, "not loading, progress 1", "\(br.state.isLoading) \(br.state.progress)")
          ctx.expect(!br.state.canGoBack, "cannot go back yet")
          ctx.expect(br.probe.changes(.url) > 0 && br.probe.changes(.title) > 0 && br.probe.changes(.loading) > 0, "url/title/loading callbacks delivered")
        }
        try await ctx.step("navigate to B") {
          br.handle.load(b)
          try await ctx.waitForLoad(br, url: b)
          try await ctx.waitUntil("title Nav B + canGoBack", timeout: 5) { br.state.title == "Nav B" && br.state.canGoBack }
        }
        try await ctx.step("back / forward") {
          br.handle.goBack()
          try await ctx.waitUntil("back to A", timeout: 10) { br.state.title == "Nav A" && br.state.canGoForward && !br.state.isLoading }
          br.handle.goForward()
          try await ctx.waitUntil("forward to B", timeout: 10) { br.state.title == "Nav B" && !br.state.isLoading }
        }
        try await ctx.step("reload re-requests the document") {
          let hits = await f.hits("/nav/b.html")
          let load1 = try await ctx.js(br.handle, "window.__loadId").string
          br.handle.reload(ignoringCache: false)
          try await ctx.waitUntil("reloaded (new __loadId)", timeout: 10) {
            (try? await ctx.js(br.handle, "window.__ready && window.__loadId").string).map { $0 != load1 } ?? false
          }
          ctx.expectEqual(await f.hits("/nav/b.html"), hits + 1, "server saw exactly one more request")
        }
        try await ctx.step("navigationHistory") {
          let h = await br.handle.navigationHistory()
          ctx.expect(h.count >= 2, "≥2 entries", "\(h)")
          ctx.expect(h.contains { $0.offset == 0 && $0.url?.path == "/nav/b.html" }, "current entry at offset 0 is B", "\(h)")
          ctx.expect(h.contains { $0.offset == -1 && $0.url?.path == "/nav/a.html" }, "A at offset -1", "\(h)")
        }
        try await ctx.step("same-document: hash + pushState") {
          try await ctx.click("#hash", in: br)
          try await ctx.waitUntil("url fragment #section", timeout: 5) { br.state.url?.fragment == "section" }
          _ = try? await ctx.js(br.handle, "(window.scrollTo(0, 0), true)")   // #section is 1400 px down; #push is at the top
          await ctx.sleep(0.2)  // the scroll reaches the screen before the click
          try await ctx.click("#push", in: br)
          let pushed = await ctx.poll(timeout: 5) { br.state.url?.query == "pushed=1" && br.state.title == "Nav B pushed" }
          let page = try await ctx.js(br.handle, "({href: location.href, title: document.title, pushed: window.__result.pushed || false})")
          ctx.expect(pushed, "pushState url + title reported", "state url=\(br.state.url?.absoluteString ?? "nil") title=\(br.state.title); page \(page.brief())")
        }
      }

      s.test("nav: stopLoading on a hanging request", requires: web) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/nav/a.html"))
        br.handle.load(try ctx.fixture("/hang"))
        try await ctx.waitUntil("loading started", timeout: 5) { br.state.isLoading }
        br.handle.stopLoading()
        try await ctx.waitUntil("stopped", timeout: 5) { !br.state.isLoading }
        ctx.expectEqual(br.state.url?.path, "/nav/a.html", "stays on the committed page")
      }

      s.test("nav: title and favicon updates flow to the delegate", requires: web) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/nav/title-change.html"))
        try await ctx.waitUntil("title reached 'Title 5'", timeout: 8) { br.state.title == "Title 5" }
        ctx.expect(br.probe.changes(.title) >= 5, "≥5 title callbacks", "\(br.probe.changes(.title))")
        try await ctx.waitUntil("favicon callback(s)", timeout: 8) { br.probe.faviconUpdates >= 1 }
        ctx.expect(br.state.faviconURL != nil, "faviconURL set")
        try await ctx.waitUntil("favicon changed after script swap", timeout: 8) { br.state.faviconURL?.query?.contains("0ea5e9") ?? false }
      }

      s.test("nav: navigation policy sees main/sub-frame requests and can cancel", requires: web) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/nav/a.html"))
        br.probe.navigationPolicy = { $0.url.path == "/nav/c.html" ? .cancel : .allow }
        try await ctx.click("#to-c", in: br)
        try await ctx.waitUntil("policy asked for /nav/c.html", timeout: 5) { br.probe.navigationRequests.contains { $0.url.path == "/nav/c.html" } }
        if let r = br.probe.navigationRequests.last(where: { $0.url.path == "/nav/c.html" }) {
          ctx.expect(r.isMainFrame, "isMainFrame")
          ctx.expect(r.userGesture, "userGesture for a clicked link")
          ctx.expect(!r.isRedirect, "not a redirect")
          ctx.log("transition: \(r.transition)")
        }
        _ = await ctx.poll(timeout: 0.8) { br.state.url?.path != "/nav/a.html" }
        ctx.expectEqual(br.state.url?.path, "/nav/a.html", "canceled navigation did not commit")
        br.probe.navigationPolicy = { _ in .allow }
        br.handle.load(try ctx.fixture("/stress/iframes", ["n": "2"]))
        try await ctx.waitUntil("sub-frame requests reported", timeout: 10) { br.probe.navigationRequests.contains { !$0.isMainFrame && $0.url.path == "/stress/frame.html" } }
      }

      s.test("nav: network errors map to LoadError codes", requires: web) { ctx in
        let f = ctx.fixtures!
        let br = try await ctx.openBrowser(try ctx.fixture("/nav/a.html"))
        let cases: [(String, URL, Int)] = [
          ("connection refused", f.refusedOrigin ?? URL(string: "http://127.0.0.1:1/")!, -102),
          ("DNS failure", f.invalidHostURL ?? URL(string: "http://dew-e2e-does-not-exist.invalid/")!, -105),
          ("redirect loop", f.url("/redirect-loop"), -310),
        ]
        for (name, url, code) in cases {
          try await ctx.step(name) {
            br.handle.load(url)
            try await ctx.waitUntil("\(name) → \(code)", timeout: 15) { br.state.lastError?.code == code && !br.state.isLoading }
          }
        }
        try await ctx.step("HTTP 404 is a page, not a net error") {
          br.handle.load(f.url("/status/404"))
          try await ctx.waitForLoad(br, url: f.url("/status/404"))
          ctx.expect(br.state.lastError == nil, "no lastError for 404", "\(String(describing: br.state.lastError))")
          ctx.expectEqual(br.state.title, "Status 404", "404 page rendered")
        }
      }

      // A failed load commits Chromium's error page with `OnLoadError` alone (no `OnLoadStart`); the error stays until a
      // document commits. Chromium retries an error page on its own (auto-reload at +1 s, +5 s, 30 s… while visible).
      s.test("errors: a page that failed while its server was down loads on Chromium's own retry; its error clears", requires: web) { ctx in
        let f = ctx.fixtures!
        let origin = try ctx.unwrap(f.comebackOrigin, "comeback origin")
        await f.setComeback(up: false)
        ctx.onCleanup { await f.setComeback(up: false) }
        let br = try await ctx.openBrowser(try ctx.fixture("/nav/a.html"))
        // Its picture never arrives (the server holds it): once the page commits it never finishes loading, so an error
        // that goes before then went at the commit.
        let url = origin.appending(path: "engine/main-content.html")
        ctx.onCleanup { br.handle.stopLoading() }
        let starts = br.probe.mainDocumentStarts
        br.handle.load(url)
        try await ctx.waitUntil("server down → ERR_CONNECTION_REFUSED", timeout: 15) { br.state.lastError?.code == -102 && !br.state.isLoading }
        ctx.expectEqual(br.probe.mainDocumentStarts, starts, "the error page's commit isn't a document (no OnLoadStart)")
        ctx.expect(br.state.mainContentLoadedAt == nil, "an error page is no main content")
        let up = await f.setComeback(up: true)
        ctx.expect(up, "the server is back")
        let start = Date()
        try await ctx.waitUntil("Chromium's retry committed the page and the error cleared", timeout: 20) { br.state.lastError == nil }
        ctx.metric("errors.comeback.clear_after_server_back", Date().timeIntervalSince(start) * 1000)
        ctx.expect(br.state.isLoading, "cleared while the retry is still loading (at its commit, not its load end)")
        ctx.expectEqual(br.state.documentURL?.absoluteString, url.absoluteString, "the failed address itself committed")
        ctx.expect(br.probe.mainDocumentStarts > starts, "the retry committed a document")
        try await ctx.waitUntil("its main content is in", timeout: 10) { br.state.mainContentLoadedAt != nil && br.state.title == "Main content" }
        _ = await ctx.poll(timeout: 1) { !br.state.isLoading || br.state.lastError != nil }
        ctx.expect(br.state.isLoading && br.state.lastError == nil, "still loading (its picture never comes), and no error")
      }

      s.test("errors: a real failure keeps its error while Chromium retries; another page clears it", requires: web) { ctx in
        let f = ctx.fixtures!
        let br = try await ctx.openBrowser(try ctx.fixture("/nav/a.html"))
        let cases: [(String, URL, Int, TimeInterval)] = [
          ("connection refused", try ctx.unwrap(f.refusedOrigin, "refused origin").appending(path: "nav/b.html"), -102, 7),
          ("DNS failure", f.invalidHostURL ?? URL(string: "http://dew-e2e-does-not-exist.invalid/")!, -105, 7),
        ]
        for (name, url, code, watch) in cases {
          try await ctx.step(name) {
            br.handle.load(url)
            try await ctx.waitUntil("\(name) → \(code)", timeout: 15) { br.state.lastError?.code == code && !br.state.isLoading }
            let starts = br.probe.mainDocumentStarts
            let events = br.probe.stateEvents.count
            // Chromium retries at +1 s and +5 s (the page is visible); each retry fails again.
            let kept = !(await ctx.poll(timeout: watch, interval: 0.05) { br.state.lastError?.code != code })
            let retries = zip(br.probe.stateEvents.dropFirst(events), br.probe.stateEvents.dropFirst(events + 1)).filter { !$0.0.state.isLoading && $0.1.state.isLoading }.count
            ctx.log("\(name): \(retries) retries seen while watching \(Int(watch)) s")
            ctx.expect(kept, "the error stayed through Chromium's retries")
            ctx.expectEqual(br.probe.mainDocumentStarts, starts, "nothing committed")
            ctx.expect(br.state.mainContentLoadedAt == nil, "no main content")
          }
        }
        try await ctx.step("another page clears it") {
          let other = f.url("/nav/c.html")
          br.handle.load(other)
          try await ctx.waitForLoad(br, url: other)
          ctx.expect(br.state.lastError == nil, "error cleared", "\(String(describing: br.state.lastError))")
          ctx.expect(br.state.mainContentLoadedAt != nil, "its main content is in")
        }
      }

      s.test("load: main content in at DOMContentLoaded (a fake one doesn't count), reset by each commit; pending navigations", requires: web) { ctx in
        let f = ctx.fixtures!
        let br = try await ctx.openBrowser(try ctx.fixture("/nav/a.html"))
        ctx.expect(br.state.mainContentLoadedAt != nil, "a loaded page's main content is in")
        ctx.expect(br.state.navigationPendingSince == nil, "nothing pending")
        try await ctx.step("a page whose picture never arrives: main content in, still loading") {
          let url = f.url("/engine/main-content.html")
          br.handle.load(url)
          try await ctx.waitUntil("main content in", timeout: 10) { br.state.documentURL?.path == url.path && br.state.mainContentLoadedAt != nil }
          _ = await ctx.poll(timeout: 1) { !br.state.isLoading }
          ctx.expect(br.state.isLoading, "still loading (isLoading unchanged by the signal)")
          ctx.expect(br.state.navigationPendingSince == nil, "committed")
        }
        try await ctx.step("a streamed page: in once its HTML is, not at its commit") {
          let url = f.url("/slow-body", ["ms": "2000", "chunks": "4"])
          br.handle.load(url)
          try await ctx.waitUntil("committed", timeout: 10) { br.state.documentURL?.path == "/slow-body" }
          let committed = Date()
          ctx.expect(br.state.mainContentLoadedAt == nil, "reset at the commit: the previous page's doesn't count")
          _ = await ctx.poll(timeout: 0.6) { br.state.mainContentLoadedAt != nil }
          ctx.expect(br.state.mainContentLoadedAt == nil, "not before DOMContentLoaded")
          try await ctx.waitUntil("main content in", timeout: 10) { br.state.mainContentLoadedAt != nil }
          ctx.metric("load.slow_body.main_content_after_commit", Date().timeIntervalSince(committed) * 1000)
        }
        try await ctx.step("a page firing its own DOMContentLoaded early: only the browser's counts") {
          // Its parser waits on a script the server holds until the gate opens: the real DOMContentLoaded can't come before.
          await f.setGate("early-dcl", closed: true)
          ctx.onCleanup { await f.setGate("early-dcl", closed: false) }
          let url = f.url("/engine/early-dcl.html")
          br.handle.load(url)
          try await ctx.waitUntil("committed", timeout: 10) { br.state.documentURL?.path == url.path }
          try await ctx.waitUntil("the page fired its own DOMContentLoaded", timeout: 10) {
            (try? await ctx.js(br.handle, "window.__early !== undefined"))?.bool == true
          }
          _ = await ctx.poll(timeout: 0.3) { br.state.mainContentLoadedAt != nil }
          ctx.expect(br.state.mainContentLoadedAt == nil, "the page's own events didn't count (its parser is still held)")
          let opened = Date()
          await f.setGate("early-dcl", closed: false)
          try await ctx.waitUntil("main content in", timeout: 10) { br.state.mainContentLoadedAt != nil }
          ctx.expect((br.state.mainContentLoadedAt ?? .distantPast) >= opened, "it came once the parser was let go")
        }
        try await ctx.step("the same address reloaded: a new document, signal again") {
          let before = try ctx.unwrap(br.state.mainContentLoadedAt, "main content time")
          let starts = br.probe.mainDocumentStarts
          br.handle.reload(ignoringCache: false)
          try await ctx.waitUntil("reloaded", timeout: 10) { br.probe.mainDocumentStarts > starts && !br.state.isLoading }
          let after = try ctx.unwrap(br.state.mainContentLoadedAt, "main content time after the reload")
          ctx.expect(after > before, "a later document's time")
        }
        try await ctx.step("a slow server behind a redirect: pending until the commit, since its start") {
          let url = f.url("/redirect", ["to": "/slow?ms=1500"])
          br.handle.load(url)
          try await ctx.waitUntil("pending", timeout: 5) { br.state.navigationPendingSince != nil }
          let since = br.state.navigationPendingSince
          var same = true
          try await ctx.waitUntil("committed", timeout: 10) {
            if let s = br.state.navigationPendingSince, s != since { same = false }
            return br.state.documentURL?.path == "/slow"
          }
          ctx.expect(same, "the redirect kept the time")
          ctx.expect(br.state.navigationPendingSince == nil, "not pending once committed")
        }
        try await ctx.step("a new browser's first page from a slow server: the about:blank it starts with doesn't end the wait") {
          let fresh = try await ctx.openBrowser(f.url("/slow", ["ms": "1500"]), waitForLoad: false)
          try await ctx.waitUntil("pending", timeout: 5) { fresh.state.navigationPendingSince != nil }
          _ = await ctx.poll(timeout: 0.8) { fresh.state.navigationPendingSince == nil || fresh.state.documentURL?.path == "/slow" }
          ctx.expect(fresh.state.navigationPendingSince != nil && fresh.state.documentURL?.path != "/slow",
                     "still pending while the server hasn't answered", "document \(fresh.state.documentURL?.absoluteString ?? "nil")")
          try await ctx.waitUntil("committed", timeout: 10) { fresh.state.documentURL?.path == "/slow" }
          ctx.expect(fresh.state.navigationPendingSince == nil, "not pending once committed")
          try await ctx.waitUntil("main content in", timeout: 10) { fresh.state.mainContentLoadedAt != nil }
        }
        // A separate-cookies profile starts on its own (Chromium loads it from disk), and a page asked for meanwhile gets its
        // browser once it has. Until then the page read as not loading at its address, so a wait for its load ended at once
        // and a script sent then ran in the empty document the browser starts with (localStorage: "Access is denied").
        try await ctx.step("a new browser's first page in a separate-cookies profile that's still starting reads as loading, then loads once") {
          let profile = ProfileKind.isolated(id: "e2e-first-page-\(UUID().uuidString)")
          ctx.onCleanup { await ctx.engine.deleteProfileData(profile) }
          let url = f.url("/engine/basic.html", ["via": "starting-profile"])
          let before = await f.hits(url.path)
          let fresh = try await ctx.openBrowser(url, profile: profile, waitForLoad: false, foreground: false)
          ctx.log("right after the ask: browser \(fresh.handle.id.rawValue > 0 ? "made" : "not made yet"), loading \(fresh.state.isLoading)")
          ctx.expect(fresh.handle.id.rawValue < 0, "the profile is still starting: no browser yet")
          ctx.expect(fresh.state.isLoading, "reads as loading while its profile starts")
          try await ctx.waitForLoad(fresh, url: url)
          let href = try? await ctx.js(fresh.handle, "location.href").string
          ctx.expectEqual(href, url.absoluteString, "a script runs in the page, not in the empty document before it")
          ctx.expectEqual(try? await ctx.js(fresh.handle, "(localStorage.setItem('first-page', '1'), localStorage.getItem('first-page'))").string,
                          "1", "its storage opens")
          _ = await ctx.poll(timeout: 0.5) { await f.hits(url.path) - before > 1 || fresh.probe.mainDocumentStarts > 1 }
          let beforeDocument = fresh.probe.stateEvents.prefix { $0.state.documentURL?.path != url.path }
          ctx.expect(!beforeDocument.contains { !$0.state.isLoading }, "never read as not loading before its document came",
                     "\(beforeDocument.map { "\($0.state.isLoading ? "loading" : "not loading") \($0.state.url?.path ?? "nil")" })")
          ctx.expectEqual(fresh.probe.mainDocumentStarts, 1, "one document")
          ctx.expectEqual(await f.hits(url.path) - before, 1, "one request for the page: it loaded once")
          ctx.expect(fresh.state.lastError == nil, "no error", "\(String(describing: fresh.state.lastError))")
          // Closed before its browser is made (another profile still starting): it stops reading as loading.
          let other = ProfileKind.isolated(id: "e2e-first-page-\(UUID().uuidString)")
          ctx.onCleanup { await ctx.engine.deleteProfileData(other) }
          let closed = try await ctx.openBrowser(url, profile: other, waitForLoad: false, foreground: false)
          ctx.expect(closed.handle.id.rawValue < 0 && closed.state.isLoading, "a page closed while its profile starts: waiting for it, loading")
          closed.handle.close(force: true)
          try await ctx.waitUntil("not loading once closed", timeout: 5) { !closed.state.isLoading }
        }
        try await ctx.step("a server that never answers, stopped: not pending any more") {
          br.handle.load(f.url("/hang"))
          try await ctx.waitUntil("pending", timeout: 5) { br.state.navigationPendingSince != nil }
          _ = await ctx.poll(timeout: 0.5) { br.state.navigationPendingSince == nil }
          ctx.expect(br.state.navigationPendingSince != nil, "still pending")
          br.handle.stopLoading()
          try await ctx.waitUntil("not pending", timeout: 5) { br.state.navigationPendingSince == nil }
        }
      }

      s.test("auth: HTTP Basic credentials via requestsHTTPAuth", requires: web) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/nav/a.html"))
        br.probe.httpAuthCredentials = ("dew", "os")
        let url = try ctx.fixture("/auth/basic", ["user": "dew", "pass": "os"])
        br.handle.load(url)
        try await ctx.waitUntil("authorized page", timeout: 10) { br.state.title == "Authorized" }
        ctx.expect(br.probe.authRequests.contains { $0.realm == "Dew E2E" }, "auth request with realm", "\(br.probe.authRequests)")
      }

      // MARK: Popups
      for (flow, button, expectPopup) in [("sized", "#open-sized", true), ("async", "#open-async", true), ("unsized", "#open-unsized", false), ("empty-url", "#open-empty", true)] {
        s.test("popup: OAuth \(flow) — opener kept, token posted, popup closes", requires: web) { ctx in
          let f = ctx.fixtures!
          await f.clearReports()
          let br = try await ctx.openBrowser(try ctx.fixture("/popup/opener.html"))
          var child: E2EBrowser?
          br.probe.onChild = { c in child = ctx.adoptChild(c, name: "oauth-popup") }
          try await ctx.click(button, in: br)
          let opened = await ctx.poll(timeout: 10) { !br.probe.openRequests.isEmpty && child != nil }
          if !opened {
            let ep = ctx.suiteContext.storage["engineProbe"] as? E2EEngineProbe
            let r = try await ctx.pageResult(br.handle)
            try ctx.fail("willOpen + didOpenChild (willOpen=\(br.probe.openRequests.map { "\($0.disposition) gesture=\($0.userGesture)" }), children=\(br.probe.children.count), unparented=\(ep?.unparented.count ?? -1), page opened=\(r["opened"].brief()) returnedNull=\(r["openReturnedNull"].brief()))")
          }
          let req = br.probe.openRequests[0]
          if expectPopup {
            ctx.expectEqual(req.disposition, .newPopup, "disposition for window.open with features")
            ctx.expect(req.features.width == 500 || req.features.width == 480, "popup width from features", "\(req.features)")
            ctx.expect(req.features.height == 600 || req.features.height == 640, "popup height from features", "\(req.features)")
          } else {
            ctx.expect(req.disposition == .newForegroundTab || req.disposition == .newWindow, "unsized window.open → tab/window", "\(req.disposition)")
          }
          ctx.expect(req.userGesture, "user gesture reported", "\(req)")
          try await ctx.waitForJS(br.handle, "window.__result.pass === true", timeout: 20)
          _ = await ctx.poll(timeout: 3) { await f.report("popup.provider.hasOpener") != .null }   // keepalive POST may trail
          // The token can only arrive through window.opener.postMessage, so `pass` already proves the opener; the
          // provider's own server report (keepalive POST) is informational.
          let providerOpener = await f.report("popup.provider.hasOpener")
          ctx.log("provider report hasOpener=\(providerOpener.brief())")
          ctx.expect((child?.probe.closeRequests ?? 0) >= 1, "popup's window.close() reached browserDidRequestClose")
          let r = try await ctx.pageResult(br.handle)
          ctx.metric("popup.token_ms", r["tokenAfterMs"].double ?? .nan)
          ctx.metric("popup.closed_ms", r["closedAfterMs"].double ?? .nan)
        }
      }

      s.test("popup: link/open dispositions (target=_blank, ⌘/⇧/middle-click, window.open)", requires: web) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/popup/links.html"))
        br.probe.openDecision = { _ in .handled }   // the app would open these itself; we only check classification
        @MainActor func expectOpen(_ what: String, _ action: () async throws -> Void, _ ok: @escaping (OpenDisposition) -> Bool) async throws {
          let n = br.probe.openRequests.count
          try await action()
          let got = await ctx.poll(timeout: 5) { br.probe.openRequests.count > n }
          if !got {
            let ep = ctx.suiteContext.storage["engineProbe"] as? E2EEngineProbe
            let lastClick = try await ctx.js(br.handle, "window.__last_click || null")
            try ctx.fail("\(what) → willOpen (no request; unparented=\(ep?.unparented.count ?? -1), page url=\(br.state.url?.path ?? "nil"), last click \(lastClick.brief()))")
          }
          let d = br.probe.openRequests.last!.disposition
          ctx.expect(ok(d), "\(what) disposition", "\(d)")
        }
        try await expectOpen("target=_blank", { try await ctx.click("#blank", in: br) }) { $0 == .newForegroundTab }
        try await expectOpen("⌘-click", { try await ctx.click("#plain", in: br, modifiers: .command) }) { $0 == .newBackgroundTab }
        try await expectOpen("⇧⌘-click", { try await ctx.click("#plain", in: br, modifiers: [.command, .shift]) }) { $0 == .newForegroundTab }
        try await expectOpen("middle-click", { try await ctx.click("#plain", in: br, button: .middle) }) { $0 == .newBackgroundTab }
        try await expectOpen("⇧-click", { try await ctx.click("#plain", in: br, modifiers: .shift) }) { $0 == .newWindow }
        try await expectOpen("window.open(url)", { try await ctx.click("#wopen", in: br) }) { $0 == .newForegroundTab }
        try await expectOpen("window.open(url,_blank,features)", { try await ctx.click("#wopen-features", in: br) }) { $0 == .newPopup }
        ctx.expectEqual(br.state.url?.path, "/popup/links.html", "opener page did not navigate")
      }

      s.test("popup: target=_blank child is a live engine browser (opener semantics per rel)", requires: web) { ctx in
        let f = ctx.fixtures!
        await f.clearReports()
        let br = try await ctx.openBrowser(try ctx.fixture("/popup/links.html"))
        var children: [E2EBrowser] = []
        br.probe.onChild = { c in children.append(ctx.adoptChild(c, name: "child\(children.count)")) }
        try await ctx.click("#blank-opener", in: br)
        try await ctx.waitUntil("child reported", timeout: 10) { await f.report("popup.child.hasOpener.blank-opener") != .null }
        ctx.expectEqual(await f.report("popup.child.hasOpener.blank-opener"), .bool(true), "rel=opener keeps window.opener")
        try await ctx.waitForJS(br.handle, "window.__result['childHello.blank-opener']", timeout: 5)
        try await ctx.click("#blank", in: br)
        try await ctx.waitUntil("second child reported", timeout: 10) { await f.report("popup.child.hasOpener.blank") != .null }
        ctx.expectEqual(await f.report("popup.child.hasOpener.blank"), .bool(false), "plain target=_blank is noopener (Chromium default)")
        ctx.expectEqual(children.count, 2, "two child browsers adopted")
      }

      s.test("popup: window.close() from a script-closable tab", requires: web) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/popup/close-self.html"))
        let len = try await ctx.js(br.handle, "history.length").int ?? 0
        try await ctx.click("#close", in: br)
        if len <= 1 {
          try await ctx.waitUntil("browserDidRequestClose", timeout: 5) { br.probe.closeRequests == 1 }
        } else {
          ctx.log("history.length=\(len): Chromium ignores window.close() for non-script-opened tabs with history; not asserted")
        }
      }

      // MARK: PiP
      s.test("pip: video Picture-in-Picture via page gesture and togglePictureInPicture()", requires: web.union([.foreground])) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/media/video.html"))
        try await ctx.waitForJS(br.handle, "(window.__result.frames||0) > 10", timeout: 10)
        try await ctx.waitUntil("state.hasVideo", timeout: 5) { br.state.hasVideo }
        try await ctx.click("#pip", in: br)
        let entered = await ctx.poll(timeout: 8) { (try? await ctx.js(br.handle, "window.__result.inPip === true").bool) == true }
        if !entered {
          let r = try await ctx.pageResult(br.handle)
          try ctx.fail("video entered PiP after a real click (pipRequest=\(r["pipRequest"].brief()), pipEnabled=\(r["pipEnabled"].brief()))")
        }
        try await ctx.waitUntil("state.isInPictureInPicture", timeout: 5) { br.state.isInPictureInPicture }
        ctx.capture(br.window, "pip-open")
        try await ctx.click("#exit", in: br)
        try await ctx.waitForJS(br.handle, "window.__result.inPip === false", timeout: 8)
        try await ctx.waitUntil("state leaves PiP", timeout: 5) { !br.state.isInPictureInPicture }
        br.handle.togglePictureInPicture()
        try await ctx.waitForJS(br.handle, "window.__result.inPip === true", timeout: 8)
        br.handle.togglePictureInPicture()
        try await ctx.waitForJS(br.handle, "window.__result.inPip === false", timeout: 8)
        // The player card's ✕ closes it; asked with none open, it opens nothing.
        br.handle.togglePictureInPicture()
        try await ctx.waitForJS(br.handle, "window.__result.inPip === true", timeout: 8)
        br.handle.exitPictureInPicture()
        try await ctx.waitForJS(br.handle, "window.__result.inPip === false", timeout: 8)
        br.handle.exitPictureInPicture()
        _ = await ctx.poll(timeout: 1) { (try? await ctx.js(br.handle, "window.__result.inPip")) == .bool(true) }
        ctx.expect(try await ctx.js(br.handle, "window.__result.inPip") == .bool(false), "closing again opens nothing")
      }

      s.test("pip: the video Picture-in-Picture window has rounded corners", requires: web.union([.inProcessGPU, .captures, .foreground])) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/media/video.html"))
        try await ctx.waitForJS(br.handle, "(window.__result.frames||0) > 10", timeout: 10)
        br.handle.togglePictureInPicture()
        try await ctx.waitForJS(br.handle, "window.__result.inPip === true", timeout: 8)
        var found: NSWindow?
        try await ctx.waitUntil("Chrome's PiP window is on screen", timeout: 5) {
          found = NSApp.windows.first { $0.isVisible && $0.level == .floating && $0.className.contains("NativeWidgetMacFramelessNSWindow") }
          return (found?.alphaValue ?? 0) > 0.99
        }
        let pip = try ctx.unwrap(found, "PiP window")
        // Same corners as the pages.
        if let main = NSApp.windows.first(where: { $0 is MainWindow }) {
          let page = ShellGeometry.pageCornerRadius(windowCornerRadius: WindowCorners.radius(of: main))
          ctx.expectEqual(pip.contentView?.layer?.cornerRadius ?? -1, page, "the PiP window is rounded like the pages")
        } else {
          ctx.log("no main window: the page radius comparison is skipped")
        }
        await ctx.sleep(0.5)  // fade-in and first video frames
        let img = try ctx.unwrap(ctx.capture(pip, "pip-window"), "capture")
        if let framed = E2ECapture.windowImage(pip, framing: true).flatMap(E2ECapture.pngData) {
          ctx.attach(framed, name: "pip-window-with-shadow.png")
        }
        let (w, h, scale) = (pip.frame.width, pip.frame.height, CGFloat(img.width) / pip.frame.width)
        @MainActor func alpha(_ x: CGFloat, _ y: CGFloat) -> Int { E2ECapture.pixel(img, atTopLeftPoint: CGPoint(x: x, y: y), scale: scale)?.a ?? -1 }
        // The top row too: the frame's zero-height titlebar drew a line there, out to square corners.
        let corners = [alpha(1, 1), alpha(w - 2, 1), alpha(1, h - 2), alpha(w - 2, h - 2), alpha(2, 0), alpha(w - 3, 0)]
        ctx.expect(corners.allSatisfy { $0 >= 0 && $0 < 5 }, "the PiP window's corners are transparent", "alpha \(corners) in \(Int(w))x\(Int(h))")
        let edges = [alpha(w / 2, 1), alpha(1, h / 2), alpha(w / 2, h - 2), alpha(w - 2, h / 2)]
        ctx.expect(edges.allSatisfy { $0 > 250 }, "its edges are drawn up to the rounding", "alpha \(edges)")
        br.handle.togglePictureInPicture()
        try await ctx.waitForJS(br.handle, "window.__result.inPip === false", timeout: 8)
      }

      s.test("pip: Document Picture-in-Picture window (Meet-style) opens, hosts content, closes", requires: web.union([.foreground])) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/media/docpip.html"))
        var pip: E2EBrowser?
        br.probe.onChild = { c in pip = ctx.adoptChild(c, name: "docpip", floating: true) }
        try await ctx.click("#open", in: br)
        _ = await ctx.poll(timeout: 10) { (try? await ctx.js(br.handle, "window.__result.open === true || !!window.__result.openError").bool) == true }
        let r = try await ctx.pageResult(br.handle)
        try ctx.require(r["open"] == .bool(true), "requestWindow resolved",
                        "open=\(r["open"].brief()) error=\(r["openError"].brief()) willOpen=\(br.probe.openRequests.map { "\($0.disposition)" }) children=\(br.probe.children.count)")
        ctx.expect(r["playerInPip"] == .bool(true), "content moved into the PiP document")
        if let req = br.probe.openRequests.first {
          ctx.expectEqual(req.disposition, .newPictureInPicture, "willOpen disposition")
        } else {
          ctx.log("engine presented Document PiP without willOpen (engine-owned window)")
        }
        if let pip { ctx.capture(pip.window, "docpip-window") }
        // Page closes its PiP window (pipWindow.close() → engine close request → the app closes the child).
        _ = try await ctx.js(br.handle, "documentPictureInPicture.window && (documentPictureInPicture.window.close(), true)")
        try await ctx.waitForJS(br.handle, "window.__result.closed >= 1 && window.__result.playerBack === true", timeout: 8)
        // Opened again, closed by the app (the player card's ✕), then by the button that toggles it.
        for (n, close) in [(2, { br.handle.exitPictureInPicture() }), (3, { br.handle.togglePictureInPicture() })] {
          try await ctx.click("#open", in: br)
          try await ctx.waitForJS(br.handle, "window.__result.opened >= \(n)", timeout: 10)
          close()
          try await ctx.waitForJS(br.handle, "window.__result.closed >= \(n)", timeout: 8)
        }
      }

      s.test("fullscreen: element.requestFullscreen → state.isFullscreen → exitFullscreen()", requires: web.union([.foreground])) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/media/fullscreen.html"))
        try await ctx.click("#enter", in: br)
        let fs = await ctx.poll(timeout: 8) { (try? await ctx.js(br.handle, "window.__result.fullscreen === true").bool) == true }
        if !fs {
          let r = try await ctx.pageResult(br.handle)
          try ctx.fail("element entered fullscreen after a real click (enterError=\(r["enterError"].brief()), fullscreenError=\(r["fullscreenError"].brief()), state.isFullscreen=\(br.state.isFullscreen))")
        }
        try await ctx.waitUntil("state.isFullscreen", timeout: 5) { br.state.isFullscreen }
        await ctx.sleep(0.8)  // the Space's own transition ends
        let vp = try await ctx.js(br.handle, "window.__result.viewport")
        ctx.log("fullscreen viewport \(vp.brief())")
        ctx.capture(br.window, "fullscreen")
        br.handle.exitFullscreen()
        try await ctx.waitForJS(br.handle, "window.__result.fullscreen === false", timeout: 8)
        try await ctx.waitUntil("state leaves fullscreen", timeout: 5) { !br.state.isFullscreen }
      }

      // MARK: Media & permissions
      s.test("media: getUserMedia → requestsMediaCapture → allow → live fake camera+mic", requires: web.union([.foreground])) { ctx in
        try ctx.requireSystemMedia(["microphone", "camera"])
        try ctx.forgetMediaPermission()
        let br = try await ctx.openBrowser(try ctx.fixture("/media/gum.html"))
        br.probe.mediaDecision = { $0 }
        try await ctx.click("#start", in: br)
        try await ctx.waitUntil("media capture request", timeout: 8) { !br.probe.mediaRequests.isEmpty }
        let req = br.probe.mediaRequests[0]
        ctx.expect(req.kinds.isSuperset(of: [.camera, .microphone]), "camera+microphone requested", "\(req.kinds)")
        ctx.expectEqual(req.origin?.host, ctx.fixtures!.baseURL.host, "request origin")
        try await ctx.waitForJS(br.handle, "window.__result.status !== 'requesting' && window.__result.status !== 'idle'", timeout: 40)
        let r0 = try await ctx.pageResult(br.handle)
        ctx.metric("gum.grant_ms", r0["grantedAfterMs"].double ?? .nan)
        ctx.expect((r0["grantedAfterMs"].double ?? 1e9) < 3000, "camera+mic stream starts within 3 s", "granted after \(r0["grantedAfterMs"].brief()) ms (known engine issue: audio start ~20 s)")
        try await ctx.waitForJS(br.handle, "window.__result.pass === true", timeout: 15)
        try await ctx.waitUntil("capture indicators", timeout: 5) { br.state.isCapturingCamera && br.state.isCapturingMicrophone }
        let r = try await ctx.pageResult(br.handle)
        ctx.log("tracks: \(r["tracks"].brief())")
        // Chrome knows the page was allowed: devices listed with ids (Meet showed "Mic not found" without), and
        // navigator.permissions says granted.
        ctx.expectEqual(r["permissionsAfter"]["camera"].string, "granted", "camera permission after Allow")
        ctx.expectEqual(r["permissionsAfter"]["microphone"].string, "granted", "microphone permission after Allow")
        let inputs = (r["devices"].array ?? []).filter { $0["kind"].string != "audiooutput" }
        ctx.expect(inputs.count >= 2 && inputs.allSatisfy { $0["hasId"] == .bool(true) }, "capture devices listed with ids", r["devices"].brief())
        try await ctx.click("#stop", in: br)
        try await ctx.waitUntil("capture indicators off", timeout: 8) { !br.state.isCapturingCamera && !br.state.isCapturingMicrophone }
      }

      s.test("media: getUserMedia denied → NotAllowedError, no capture", requires: web) { ctx in
        try ctx.forgetMediaPermission()
        let br = try await ctx.openBrowser(try ctx.fixture("/media/gum.html"))
        br.probe.mediaDecision = { _ in [] }
        try await ctx.click("#start", in: br)
        try await ctx.waitForJS(br.handle, "window.__result.status === 'error'", timeout: 10)
        ctx.expectEqual(try await ctx.js(br.handle, "window.__result.gumError").string, "NotAllowedError", "error name")
        ctx.expect(!br.state.isCapturingCamera, "no camera capture")
      }

      s.test("media: getDisplayMedia → screenVideo request → allow → frames", requires: web.union([.foreground])) { ctx in
        // With Screen Recording granted, macOS 27 answers getDisplayMedia with its own "bypass the system private window
        // picker" prompt, which only a click answers (see the denial test below). Unattended, this test can only run
        // where a person (or a future grant of that bypass) answers it.
        if CGPreflightScreenCaptureAccess() {
          try ctx.envBlocked("Screen Recording is granted: macOS 27 shows its own picker prompt, which needs a click")
        }
        let br = try await ctx.openBrowser(try ctx.fixture("/media/gdm.html"))
        br.probe.mediaDecision = { $0 }
        try await ctx.click("#share", in: br)
        try await ctx.waitUntil("screen capture request", timeout: 8) { br.probe.mediaRequests.contains { $0.kinds.contains(.screenVideo) } }
        try await ctx.waitForJS(br.handle, "window.__result.pass !== undefined", timeout: 15)
        let r = try await ctx.pageResult(br.handle)
        // Without Screen Recording the share is refused (NotAllowedError) and the permission guide comes up instead.
        if let error = r["gdmError"].string, !CGPreflightScreenCaptureAccess() {
          PermissionGuide.shared.cancel()
          try ctx.envBlocked("Screen Recording preflight is denied and getDisplayMedia returned \(error)")
        }
        ctx.expect(r["gdmOk"] == .bool(true), "getDisplayMedia resolved",
                   "\(r["gdmError"].brief()): \(r["gdmErrorMessage"].brief()); screen preflight=\(CGPreflightScreenCaptureAccess())")
        ctx.expect((r["frames"].int ?? 0) >= 5, "frames delivered", r["frames"].brief())
        if r["gdmOk"] == .bool(true) { try await ctx.waitUntil("state.isCapturingScreen", timeout: 5) { br.state.isCapturingScreen } }
      }

      s.test("media: getDisplayMedia denied → NotAllowedError", requires: web) { ctx in
        // With Screen Recording granted, macOS 27 answers getDisplayMedia with its own "bypass the system private window
        // picker" prompt before Dew's decision is asked; only a click answers it, and it takes the front, so every later
        // test would run behind it. The denial path is the one a Mac without the grant takes: test it there only.
        if CGPreflightScreenCaptureAccess() {
          try ctx.envBlocked("Screen Recording is granted: macOS 27 shows its own picker prompt before Dew can deny")
        }
        let br = try await ctx.openBrowser(try ctx.fixture("/media/gdm.html"))
        br.probe.mediaDecision = { _ in [] }
        try await ctx.click("#share", in: br)
        try await ctx.waitForJS(br.handle, "window.__result.status === 'error'", timeout: 10)
        ctx.expectEqual(try await ctx.js(br.handle, "window.__result.gdmError").string, "NotAllowedError", "error name")
      }

      s.test("media: canvas 2D + WebGL + WebGL2 readPixels", requires: web) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/media/canvas-webgl.html"))
        let r = try await ctx.waitForJS(br.handle, "window.__result.pass !== undefined && window.__result", timeout: 10)
        ctx.expect(r["canvas2d"]["ok"] == .bool(true), "canvas 2D pixels", r["canvas2d"].brief())
        ctx.expect(r["webgl"]["ok"] == .bool(true), "WebGL clear + shader pixels", r["webgl"].brief())
        ctx.expect(r["webgl2"]["ok"] == .bool(true), "WebGL2", r["webgl2"].brief())
        ctx.log("renderer: \(r["webgl"]["renderer"].brief()), webgpu: \(r["webgpu"].brief())")
      }

      s.test("media: WebRTC loopback (canvas source) — frames + getStats bytes", requires: web.union([.foreground])) { ctx in
        // A MediaStream assigned during load can hold Chromium's load event until media flows. Start after the
        // fixture is ready, so ICE failures reach the existing transport diagnostics instead of a load timeout.
        let br = try await ctx.openBrowser(try ctx.fixture("/media/webrtc.html", ["auto": "0"]))
        try await ctx.click("#start", in: br)
        let r = try await ctx.waitForJS(br.handle, "window.__result.pass !== undefined && window.__result", timeout: 25)
        if r["pass"] != .bool(true) {
          // A failed independent transport probe blocks media validation without identifying the root cause.
          let dc = try? await ctx.js(br.handle, SelfTestRunner.dataChannelLoopbackJS, timeout: 10)
          if dc != .string("ping") {
            try ctx.envBlocked("WebRTC transport setup unresolved: data-channel-only probe=\(dc?.brief() ?? "nil")")
          }
        }
        ctx.expect(r["pass"] == .bool(true), "media flowed", r["stats"].brief())
        // The pages signal 127.0.0.1 only (no Local Network prompt): the pair that carried the call shows it.
        ctx.log("webrtc pair \(r["stats"]["pair"].brief()), signaled \(r["stats"]["signaled"].brief())")
        ctx.metric("webrtc.bytes_received", r["stats"]["bytesReceived"].double ?? .nan, unit: "bytes")
        ctx.metric("webrtc.frames_decoded", r["stats"]["framesDecoded"].double ?? .nan, unit: "frames")
        ctx.expect(r["dataChannelEcho"] == .string("echo:ping"), "data channel round trip")
      }

      s.test("media: Meet-like call — camera+mic, canvas/WebGL effects, WebRTC, Document PiP pop-out", requires: web.union([.foreground])) { ctx in
        try ctx.requireSystemMedia(["microphone", "camera"])
        let br = try await ctx.openBrowser(try ctx.fixture("/media/meet.html"))
        br.probe.mediaDecision = { $0 }
        var pip: E2EBrowser?
        br.probe.onChild = { c in pip = ctx.adoptChild(c, name: "meet-pip", floating: true) }
        try await ctx.click("#join", in: br)
        let r = try await ctx.waitForJS(br.handle, "window.__result.pass !== undefined && window.__result", timeout: 30)
        ctx.expect(r["pass"] == .bool(true), "in call with media flowing", "stage=\(r["stage"].brief()) stats=\(r["stats"].brief())")
        ctx.expect((r["micPeak"].int ?? 0) > 0, "fake mic produces signal", r["micPeak"].brief())
        ctx.expect(br.state.isCapturingCamera, "camera indicator")
        try await ctx.click("#popout", in: br)
        try await ctx.waitForJS(br.handle, "window.__result.poppedOut === true || window.__result.popoutError", timeout: 10)
        ctx.expect(try await ctx.js(br.handle, "window.__result.poppedOut") == .bool(true), "remote tile popped out (Document PiP)")
        await ctx.sleep(1)  // the popped-out tile's first frames come
        let frames1 = try await ctx.js(br.handle, "window.__result.remoteFrames").int ?? 0
        await ctx.sleep(1)  // the second its frames are counted over
        let frames2 = try await ctx.js(br.handle, "window.__result.remoteFrames").int ?? 0
        ctx.expect(frames2 > frames1, "call keeps running while popped out", "\(frames1) → \(frames2)")
        if let pip { ctx.capture(pip.window, "meet-docpip") }
        try await ctx.click("#leave", in: br)
        try await ctx.waitUntil("capture stopped", timeout: 8) { !br.state.isCapturingCamera }
      }

      s.test("media: codecs — H.264/AAC (codec-enabled CEF) and VP9/Opus play", requires: web) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/media/codecs.html"))
        let r = try await ctx.waitForJS(br.handle, "window.__result.pass !== undefined && window.__result", timeout: 20)
        ctx.log("canPlayType \(r["canPlayType"].brief()) mse \(r["mse"].brief())")
        ctx.expect(r["webmPlayback"]["ok"] == .bool(true), "VP9/Opus WebM plays", r["webmPlayback"].brief())
        ctx.expect(r["canPlayType"]["h264"].string == "probably", "canPlayType H.264 = probably (ThirdParty/cef/current is the codec build)", r["canPlayType"]["h264"].brief())
        ctx.expect(r["canPlayType"]["aac"].string == "probably", "canPlayType AAC = probably", r["canPlayType"]["aac"].brief())
        ctx.expect(r["mse"]["h264"] == .bool(true), "MSE supports H.264 (YouTube/Netflix-style players)")
        ctx.expect(r["mp4Playback"]["ok"] == .bool(true), "H.264/AAC MP4 plays", r["mp4Playback"].brief())
      }

      s.test("media: audible state + mute", requires: web) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/media/audio.html"))
        try await ctx.click("#play", in: br)
        try await ctx.waitUntil("state.isAudible", timeout: 6) { br.state.isAudible }
        br.handle.setAudioMuted(true)
        try await ctx.waitUntil("state.isMuted", timeout: 3) { br.state.isMuted }
        br.handle.setAudioMuted(false)
        try await ctx.click("#stop", in: br)
        try await ctx.waitUntil("audible off", timeout: 8) { !br.state.isAudible }
      }

      // The page's media session (the sidebar's player card): what it plays, and its controls.
      s.test("media: a session starts with sound, carries the page's title, artist and handlers, takes pause, play and next, and ends with its media; a sound under 5 s is none",
             requires: web) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/media/session.html"))
        ctx.expect(br.state.mediaSession == nil, "no session before anything plays")
        _ = try await ctx.js(br.handle, "document.getElementById('play').click(), true", userGesture: true)
        try await ctx.waitUntil("a playing session", timeout: 8) { br.state.mediaSession?.isPlaying == true }
        try await ctx.waitUntil("with what the page told the media session", timeout: 5) {
          br.state.mediaSession?.title.hasPrefix("Track 1 of") == true && br.state.mediaSession?.artist == "The Fixtures"
        }
        ctx.expect(br.state.mediaSession?.canGoNext == true && br.state.mediaSession?.canGoPrevious == true, "its next and previous handlers")
        ctx.expect(br.state.isAudible, "and the page is heard")

        br.handle.mediaControl(.pause)
        try await ctx.waitUntil("pause: the session stays, paused", timeout: 5) { br.state.mediaSession?.isPlaying == false }
        ctx.expectEqual(try await ctx.js(br.handle, "document.getElementById('a').paused"), .bool(true), "the element is paused")
        // Paused, nothing polls the page: a title set now is heard as it's set.
        _ = try await ctx.js(br.handle, "navigator.mediaSession.metadata = new MediaMetadata({title: 'Set while paused', artist: 'The Fixtures'}), true")
        try await ctx.waitUntil("a title set while paused shows", timeout: 3) { br.state.mediaSession?.title == "Set while paused" }
        _ = try await ctx.js(br.handle, "document.getElementById('next').click(), true")
        try await ctx.waitUntil("and the page's next one", timeout: 3) { br.state.mediaSession?.title.hasPrefix("Track 2 of") == true }
        br.handle.mediaControl(.play)
        try await ctx.waitUntil("play", timeout: 5) { br.state.mediaSession?.isPlaying == true }
        br.handle.mediaControl(.next)
        try await ctx.waitUntil("next: the page's handler ran, the title follows", timeout: 5) { br.state.mediaSession?.title.hasPrefix("Track 3 of") == true }
        ctx.expectEqual(try await ctx.js(br.handle, "window.__result.nextDetails"), .string("nexttrack"), "called with its action")

        try await ctx.click("#end", in: br)
        try await ctx.waitUntil("its media taken away: no session", timeout: 5) { br.state.mediaSession == nil }
        br.handle.mediaControl(.play)   // nothing to ask: no error

        // Leaving the page ends its session.
        _ = try await ctx.js(br.handle, "document.getElementById('a').src = '/media/tone-long.webm', document.getElementById('play').click(), true", userGesture: true)
        try await ctx.waitUntil("a session again", timeout: 8) { br.state.mediaSession?.isPlaying == true }
        br.handle.load(try ctx.fixture("/media/session.html", ["mode": "short"]))
        try await ctx.waitUntil("gone with the document", timeout: 8) { br.state.mediaSession == nil }
        try await ctx.waitForJS(br.handle, "window.__ready === true && new URLSearchParams(location.search).get('mode') === 'short'", timeout: 10)
        _ = try await ctx.js(br.handle, "document.getElementById('play').click(), true", userGesture: true)
        try await ctx.waitUntil("the short sound is heard", timeout: 8) { br.state.isAudible }
        _ = await ctx.poll(timeout: 0.5) { br.state.mediaSession != nil }
        ctx.expect(br.state.mediaSession == nil, "a 3 s sound is no session")

        // A handler the page took in its very first script, before anything else ran, is heard too.
        br.handle.load(try ctx.fixture("/media/session.html", ["early": "1"]))
        try await ctx.waitForJS(br.handle, "window.__ready === true && new URLSearchParams(location.search).get('early') === '1'", timeout: 10)
        _ = try await ctx.js(br.handle, "document.getElementById('play').click(), true", userGesture: true)
        try await ctx.waitUntil("a session with the early handler", timeout: 8) { br.state.mediaSession?.isPlaying == true && br.state.mediaSession?.canGoNext == true }
        br.handle.mediaControl(.next)
        try await ctx.waitForJS(br.handle, "window.__earlyNext === true", timeout: 5)
      }

      s.test("media: autoplay audio in a closed shadow root and detached new Audio arm the observer without calling play()",
             requires: web) { ctx in
        // 1. Fresh document (kMediaKeeper not armed yet): closed shadow root <audio autoplay> without .play().
        let br = try await ctx.openBrowser(try ctx.fixture("/nav/a.html"))
        _ = try await ctx.js(br.handle, """
          (() => {
            const host = document.createElement('div');
            document.body.appendChild(host);
            const sr = host.attachShadow({ mode: 'closed' });
            const a = document.createElement('audio');
            a.autoplay = true;
            a.src = '/media/tone-long.webm';
            window.__shadowAudio = a;
            sr.appendChild(a);
            return true;
          })()
          """, userGesture: true)
        try await ctx.waitUntil("closed shadow root autoplay audio is heard", timeout: 8) {
          br.state.isAudible && br.state.mediaSession?.isPlaying == true
        }
        br.handle.mediaControl(.pause)
        try await ctx.waitUntil("pause reaches closed shadow root autoplay audio", timeout: 5) {
          br.state.mediaSession?.isPlaying == false
        }
        ctx.expectEqual(try await ctx.js(br.handle, "window.__shadowAudio.paused"), .bool(true), "shadow audio paused")

        // 2. Already-armed document: a second closed shadow root created after arming is still observed.
        _ = try await ctx.js(br.handle, """
          (() => {
            const host = document.createElement('div');
            document.body.appendChild(host);
            const sr = host.attachShadow({ mode: 'closed' });
            const a = document.createElement('audio');
            a.autoplay = true;
            a.src = '/media/tone-long.webm';
            window.__shadowAudio2 = a;
            sr.appendChild(a);
            return true;
          })()
          """, userGesture: true)
        try await ctx.waitUntil("post-arm closed shadow root autoplay audio is heard", timeout: 8) {
          br.state.isAudible && br.state.mediaSession?.isPlaying == true
        }
        br.handle.mediaControl(.pause)
        try await ctx.waitUntil("pause reaches second shadow audio", timeout: 5) {
          br.state.mediaSession?.isPlaying == false
        }

        // 3. Fresh document: detached `new Audio(...)` with autoplay = true (never appended, never calls .play()).
        br.handle.load(try ctx.fixture("/nav/b.html"))
        try await ctx.waitUntil("previous session cleared on navigation", timeout: 8) { br.state.mediaSession == nil }
        _ = try await ctx.js(br.handle, """
          (() => {
            const a = new Audio('/media/tone-long.webm');
            a.autoplay = true;
            window.__detachedAudio = a;
            return true;
          })()
          """, userGesture: true)
        try await ctx.waitUntil("detached autoplay Audio is heard", timeout: 8) {
          br.state.isAudible && br.state.mediaSession?.isPlaying == true
        }
        br.handle.mediaControl(.pause)
        try await ctx.waitUntil("pause reaches detached autoplay Audio", timeout: 5) {
          br.state.mediaSession?.isPlaying == false
        }
        ctx.expectEqual(try await ctx.js(br.handle, "window.__detachedAudio.paused"), .bool(true), "detached audio paused")
      }

      // A site's Auto-Play setting (Chromium patch 0073), written as the app maps it (`Permission.contentSettingValue`,
      // `CEFBrowserEngine.coreContentSetting`). Allow: everything plays. Silent only: the muted video plays; the one with
      // sound and a `play()` without a click wait until a click in the page. Never: nothing plays until then, muted
      // included. The same holds in a cross-site frame and a sandboxed one (each in its own process, an opaque origin for
      // the sandboxed one), and for the Default settings row (the engine's default, no site exception). A setting reaches
      // the page at its next load.
      s.test("media: Auto-Play per site — Allow plays all — Silent only plays muted video until a click — Never waits for a click (patch 0073)",
             requires: web) { ctx in
        guard DewEngineCore.autoplaySitePolicySupported else {
          try ctx.envBlocked("engine without Chromium patch 0073 (no dew_autoplay_site_policy_v1): Chromium doesn't read AUTOPLAY")
        }
        let site = try ctx.fixture("/")
        let autoplay = SitePermissionKind.autoPlay.contentSetting
        defer {
          ctx.engine.setContentSetting(autoplay, origin: site, value: .default, profile: .shared)
          ctx.engine.setDefaultContentSetting(autoplay, value: PagePreference.Permission.always.contentSettingValue)
        }
        let br = try await ctx.openBrowser(try ctx.fixture("/nav/a.html"))
        @MainActor func load(_ label: String) async throws {
          br.handle.load(try ctx.fixture("/media/autoplay.html", ["setting": label]))
          try await ctx.waitForJS(br.handle, "window.__ready === true && new URLSearchParams(location.search).get('setting') === '\(label)'",
                                  timeout: 10)
        }
        @MainActor func load(_ permission: PagePreference.Permission) async throws {
          ctx.engine.setContentSetting(autoplay, origin: site, value: permission.contentSettingValue, profile: .shared)
          try await load("\(permission)")
        }
        @MainActor func paused(_ id: String) async throws -> Bool {
          try await ctx.js(br.handle, "document.getElementById('\(id)').paused") == .bool(true)
        }
        @MainActor func framePlays(_ name: String, _ video: String) async throws -> Bool {
          try await ctx.js(br.handle, "__frame('\(name)', '\(video)')") == .bool(true)
        }
        @MainActor func clickPlay() async throws {
          _ = try await ctx.js(br.handle, "document.getElementById('play').click(), true", userGesture: true)
        }
        let framesReport = "!!(window.__frames.cross && window.__frames.sandboxed)"

        try await load(.always)
        try await ctx.waitForJS(br.handle, "__playing('muted') && __playing('sound') && __playing('called') && window.__result.calledPlay === 'ok'",
                                timeout: 10)
        try await ctx.waitForJS(br.handle, "['cross', 'sandboxed'].every((f) => __frame(f, 'muted') && __frame(f, 'sound'))", timeout: 10)

        try await load(.denyWithSound)
        try await ctx.waitForJS(br.handle, "__playing('muted') && window.__result.calledPlay === 'NotAllowedError' && \(framesReport)",
                                timeout: 10)
        try await ctx.waitForJS(br.handle, "__frame('cross', 'muted') && __frame('sandboxed', 'muted')", timeout: 10)
        _ = await ctx.poll(timeout: 1.5) { (try? await paused("sound")) == false }
        ctx.expect(try await paused("sound"), "Silent only: the video with sound waits")
        ctx.expect(try await paused("called"), "Silent only: play() with sound and no click is refused")
        for frame in ["cross", "sandboxed"] {
          ctx.expect(try await !framePlays(frame, "sound"), "Silent only: the video with sound waits in the \(frame) frame")
        }
        try await clickPlay()
        try await ctx.waitForJS(br.handle, "__playing('sound') && __playing('called')", timeout: 10)
        ctx.expect(try await !paused("muted"), "Silent only: the muted video plays on")

        try await load(.deny)
        try await ctx.waitForJS(br.handle, "window.__result.calledPlay === 'NotAllowedError' && \(framesReport)", timeout: 10)
        _ = await ctx.poll(timeout: 1.5) { (try? await paused("muted")) == false }
        ctx.expect(try await paused("muted"), "Never: the muted video waits too")
        ctx.expect(try await paused("sound"), "Never: the video with sound waits")
        for frame in ["cross", "sandboxed"] {
          ctx.expect(try await !framePlays(frame, "muted"), "Never: the muted video waits in the \(frame) frame")
          ctx.expect(try await !framePlays(frame, "sound"), "Never: the video with sound waits in the \(frame) frame")
        }
        try await clickPlay()
        try await ctx.waitForJS(br.handle, "__playing('sound') && __playing('called')", timeout: 10)

        // The Default settings row's Silent only, with no exception for the site.
        ctx.engine.setContentSetting(autoplay, origin: site, value: .default, profile: .shared)
        ctx.engine.setDefaultContentSetting(autoplay, value: PagePreference.Permission.denyWithSound.contentSettingValue)
        try await load("default-silent-only")
        try await ctx.waitForJS(br.handle, "__playing('muted') && window.__result.calledPlay === 'NotAllowedError'", timeout: 10)
        _ = await ctx.poll(timeout: 1.5) { (try? await paused("sound")) == false }
        ctx.expect(try await paused("sound"), "Default Silent only: the video with sound waits")
      }

      // MARK: Downloads
      s.test("downloads: attachment, PDF, download attribute, blob — no dialog, delegate destination", requires: web) { ctx in
        let ep = try ctx.unwrap(ctx.suiteContext.storage["engineProbe"] as? E2EEngineProbe, "engine probe installed")
        let br = try await ctx.openBrowser(try ctx.fixture("/downloads/"))
        let expected = ["#attachment": "e2e-attachment.txt", "#pdf": "e2e-document.pdf", "#attr": "e2e-renamed.txt", "#blob": "e2e-blob.txt"]
        for (sel, name) in expected.sorted(by: { $0.key < $1.key }) {
          try await ctx.step("download \(name)") {
            try await ctx.click(sel, in: br)
            try await ctx.waitUntil("\(name) completed", timeout: 15) { ep.download(named: name)?.state == .completed }
            let item = ep.download(named: name)!
            let dest = try ctx.unwrap(item.destination, "\(name) destination")
            ctx.expect(dest.deletingLastPathComponent().path == ep.downloadDirectory.path, "saved to the delegate's destination", dest.path)
            ctx.expect(FileManager.default.fileExists(atPath: dest.path), "file exists")
            ctx.expectEqual(item.originatingBrowser, br.handle.id, "originatingBrowser")
            if name == "e2e-attachment.txt" {
              ctx.expectEqual((try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? Int) ?? -1, 4096, "size")
            }
          }
        }
        ctx.expect(ep.destinationRequests.contains { $0.0 == "e2e-document.pdf" && $0.1 == "application/pdf" }, "mime type passed to destination hook", "\(ep.destinationRequests)")
      }

      s.test("downloads: large slow file progress, pause/resume, cancel", requires: web) { ctx in
        let ep = try ctx.unwrap(ctx.suiteContext.storage["engineProbe"] as? E2EEngineProbe, "engine probe installed")
        let br = try await ctx.openBrowser(try ctx.fixture("/downloads/"))
        try await ctx.click("#slow", in: br)
        try await ctx.waitUntil("download started", timeout: 10) { ep.download(named: "e2e-large.bin") != nil }
        let item = ep.download(named: "e2e-large.bin")!
        try await ctx.waitUntil("progress", timeout: 10) { item.receivedBytes > 1_000_000 }
        ctx.expectEqual(item.totalBytes, 20_971_520, "total bytes from Content-Length")
        item.pause()
        try await ctx.waitUntil("paused", timeout: 5) { item.state == .paused }
        let r1 = item.receivedBytes
        _ = await ctx.poll(timeout: 1.2) { item.receivedBytes - r1 >= 600_000 }
        ctx.expect(item.receivedBytes - r1 < 600_000, "no significant progress while paused", "\(item.receivedBytes - r1)")
        item.resume()
        try await ctx.waitUntil("resumed progress", timeout: 10) { item.state == .inProgress && item.receivedBytes > r1 + 500_000 }
        item.cancel()
        try await ctx.waitUntil("canceled", timeout: 5) { item.state == .cancelled }
      }

      // MARK: Dialogs
      s.test("dialogs: alert / confirm / prompt through requestsJSDialog", requires: web) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/dialogs/"))
        br.probe.dialogResponse = { d in
          switch d.kind {
          case .prompt: return (true, "typed by Dew E2E")
          default: return (true, nil)
          }
        }
        try await ctx.click("#alert", in: br)
        try await ctx.waitForJS(br.handle, "window.__result.alertDone === true", timeout: 8)
        try await ctx.click("#confirm", in: br)
        try await ctx.waitForJS(br.handle, "window.__result.confirmResult === true", timeout: 8)
        try await ctx.click("#prompt", in: br)
        _ = await ctx.poll(timeout: 8) { (try? await ctx.js(br.handle, "window.__result.promptResult !== undefined").bool) == true }
        ctx.expectEqual(try await ctx.js(br.handle, "window.__result.promptResult"), .string("typed by Dew E2E"), "prompt() returns the text the app answered")
        let kinds = br.probe.dialogs.map { "\($0.kind)" }
        ctx.expectEqual(kinds, ["alert", "confirm", "prompt"], "dialog kinds in order")
        ctx.expectEqual(br.probe.dialogs.first?.message, "E2E alert message", "message")
        ctx.expectEqual(br.probe.dialogs.last?.defaultPrompt, "default value", "prompt default")
        br.probe.dialogResponse = { _ in (false, nil) }
        try await ctx.click("#confirm", in: br)
        try await ctx.waitForJS(br.handle, "window.__result.confirmResult === false", timeout: 8)
        try await ctx.click("#prompt", in: br)
        try await ctx.waitForJS(br.handle, "window.__result.promptResult === null", timeout: 8)
      }

      s.test("dialogs: a close the app asks for, forced or not, is never asked by the page's beforeunload", requires: web) { ctx in
        // Every close Dew makes asks first (patch 0087) or doesn't ask (a Peek's, a pop-up's): Chrome's tab close runs
        // beforeunload too, and it's answered leave at once.
        for force in [false, true] {
          let br = try await ctx.openBrowser(try ctx.fixture("/dialogs/"))
          try await ctx.click("#beforeunload", in: br)
          try await ctx.waitForJS(br.handle, "window.__result.beforeunloadArmed === true", timeout: 5)
          br.probe.holdsDialogs = true
          br.handle.close(force: force)
          try await ctx.waitUntil("closed at once (force: \(force))", timeout: 8) { br.probe.closed == 1 }
          ctx.expect(br.probe.dialogs.isEmpty, "nothing asked (force: \(force))", "\(br.probe.dialogs.map { "\($0.kind)" })")
        }
      }

      s.test("dialogs: asked before leaving without closing (patch 0087): the page's question, its answer, the page still open",
             requires: web) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/dialogs/"))
        ctx.expect(!br.handle.mayAskBeforeLeaving, "no handler yet: nothing to ask")
        try await ctx.click("#beforeunload", in: br)
        try await ctx.waitForJS(br.handle, "window.__result.beforeunloadArmed === true", timeout: 5)
        guard br.handle.mayAskBeforeLeaving else { try ctx.envBlocked("an engine without patch 0087 (dew_page_has_before_unload_v1)") }
        for leave in [false, true] {
          br.probe.dialogResponse = { _ in (leave, nil) }
          let asked = br.probe.dialogs.count
          let answers = Count()
          ctx.expect(br.handle.askBeforeLeaving { answers.n += $0 ? 10 : 1 }, "asked")
          try await ctx.waitUntil("answered \(leave ? "Leave" : "Stay")", timeout: 8) { answers.n != 0 }
          ctx.expectEqual(answers.n, leave ? 10 : 1, "its answer is the page's question's")
          ctx.expectEqual(br.probe.dialogs.dropFirst(asked).map { "\($0.kind)" }, ["beforeUnload"], "the page asked once")
          ctx.expectEqual(br.probe.closed, 0, "the page stays open either way")
          try await ctx.waitForJS(br.handle, "document.readyState === 'complete' && window.__result.beforeunloadArmed === true", timeout: 3)
        }
        try await ctx.click("#disarm", in: br)
        try await ctx.waitForJS(br.handle, "window.__result.beforeunloadArmed === false", timeout: 5)
        try await ctx.waitUntil("no handler: nothing to ask", timeout: 3) { !br.handle.mayAskBeforeLeaving }
      }

      // In front: a WebKit page takes a click only in a key window.
      s.test("dialogs: a WebKit page asks only after the person's click; its reload's question says so; asked before leaving without closing",
             requires: web.union([.foreground])) { ctx in
        let br = try await WebKitPromptsE2ESuites.webKitPage(ctx, "/dialogs/")
        // Armed by a script of Dew's, which WebKit counts as an interaction (not Chrome): nothing asks.
        _ = try await ctx.js(br.handle, "(document.getElementById('beforeunload').click(), true)", userGesture: true)
        try await ctx.waitForJS(br.handle, "window.__result.beforeunloadArmed === true", timeout: 5)
        ctx.expect(!br.handle.mayAskBeforeLeaving, "no click of the person's yet: nothing to ask")
        ctx.expect(!br.handle.askBeforeLeaving { _ in }, "not asked")
        br.handle.reload(ignoringCache: false)
        try await ctx.waitForJS(br.handle, "window.__ready === true && !(window.__result && window.__result.beforeunloadArmed)", timeout: 10)
        ctx.expect(br.probe.dialogs.isEmpty, "its reload asked nothing", "\(br.probe.dialogs.map { "\($0.kind)" })")

        try await ctx.click("#beforeunload", in: br)
        try await ctx.waitForJS(br.handle, "window.__result.beforeunloadArmed === true", timeout: 5)
        ctx.expect(br.handle.mayAskBeforeLeaving, "clicked: it may ask")
        for leave in [false, true] {
          br.probe.dialogResponse = { _ in (leave, nil) }
          let asked = br.probe.dialogs.count
          let answers = Count()
          ctx.expect(br.handle.askBeforeLeaving { answers.n += $0 ? 10 : 1 }, "asked")
          try await ctx.waitUntil("answered \(leave ? "Leave" : "Stay")", timeout: 8) { answers.n != 0 }
          ctx.expectEqual(answers.n, leave ? 10 : 1, "its answer is the page's question's")
          ctx.expectEqual(br.probe.dialogs.dropFirst(asked).map { "\($0.kind) reload=\($0.isReload)" }, ["beforeUnload reload=false"], "the page asked once")
          ctx.expectEqual(br.probe.closed, 0, "the page stays open either way")
          try await ctx.waitForJS(br.handle, "document.readyState === 'complete' && window.__result.beforeunloadArmed === true", timeout: 3)
        }

        // Its own reload and another address ask over it, and say which; Stay keeps it.
        br.probe.dialogResponse = { _ in (false, nil) }
        var asked = br.probe.dialogs.count
        br.handle.reload(ignoringCache: false)
        try await ctx.waitUntil("its reload asked", timeout: 8) { br.probe.dialogs.count > asked }
        ctx.expectEqual(br.probe.dialogs.last.map { "\($0.kind) reload=\($0.isReload)" }, "beforeUnload reload=true", "asked for a reload")
        asked = br.probe.dialogs.count
        br.handle.load(try ctx.fixture("/nav/a.html"))
        try await ctx.waitUntil("another address asked", timeout: 8) { br.probe.dialogs.count > asked }
        ctx.expectEqual(br.probe.dialogs.last.map { "\($0.kind) reload=\($0.isReload)" }, "beforeUnload reload=false", "asked for leaving")
        _ = await ctx.poll(timeout: 0.5) { br.state.url?.path == "/nav/a.html" }
        try await ctx.waitForJS(br.handle, "window.__result.beforeunloadArmed === true", timeout: 3)

        // A close the app makes asks nothing (it asked first, or doesn't ask).
        asked = br.probe.dialogs.count
        br.probe.holdsDialogs = true
        br.handle.close(force: false)
        try await ctx.waitUntil("closed at once", timeout: 8) { br.probe.closed == 1 }
        _ = await ctx.poll(timeout: 0.3) { br.probe.dialogs.count != asked }
        ctx.expectEqual(br.probe.dialogs.count, asked, "nothing asked")
      }

      s.test("dialogs: a dialog still up when its page goes to another site, closes, or loses its process (either engine), is answered cancel and taken down",
             requires: web) { ctx in
        let cancels = Count()
        let br = try await ctx.openBrowser(try ctx.fixture("/dialogs/"))
        br.probe.holdsDialogs = true
        _ = try await ctx.js(br.handle, "(setTimeout(function () { document.getElementById('confirm').click(); }, 0), true)")
        try await ctx.waitUntil("confirm() is up", timeout: 5) { br.probe.heldDialogs.count == 1 }
        let first = br.probe.heldDialogs[0]
        first.onEngineCancel = { cancels.n += 1 }
        // Another site: the page commits in another process, and CEF resets the dialog state (OnResetDialogState).
        var other = try ctx.unwrap(URLComponents(url: try ctx.fixture("/nav/b.html"), resolvingAgainstBaseURL: false), "fixture URL")
        other.host = "localhost"
        let otherURL = try ctx.unwrap(other.url, "the other site")
        br.handle.load(otherURL)
        try await ctx.waitUntil("taken down when the page went to another site", timeout: 10) { cancels.n == 1 }
        try await ctx.waitForLoad(br, url: otherURL)
        ctx.expectEqual(br.state.title, "Nav B", "the other site loaded")
        first.respond(accept: true, text: nil)
        ctx.expectEqual(cancels.n, 1, "an answer after that changes nothing")

        let closing = try await ctx.openBrowser(try ctx.fixture("/dialogs/"))
        closing.probe.holdsDialogs = true
        _ = try await ctx.js(closing.handle, "(setTimeout(function () { document.getElementById('alert').click(); }, 0), true)")
        try await ctx.waitUntil("alert() is up", timeout: 5) { closing.probe.heldDialogs.count == 1 }
        closing.probe.heldDialogs[0].onEngineCancel = { cancels.n += 1 }
        closing.handle.close(force: true)
        try await ctx.waitUntil("closed", timeout: 8) { closing.probe.closed == 1 }
        try await ctx.waitUntil("taken down when the page closed", timeout: 5) { cancels.n == 2 }

        // Its process ends while the page waits on it (killed, as a crash would): the page shows as crashed.
        let crashStart = Date().addingTimeInterval(-1)
        ctx.onCleanup { ctx.runner.acknowledgeRendererCrashes(from: crashStart, to: Date().addingTimeInterval(25)) }
        for engine in [PageEngine.chromium, .webkit] {
          let br = engine == .webkit ? try await WebKitPromptsE2ESuites.webKitPage(ctx, "/dialogs/")
            : try await ctx.openBrowser(try ctx.fixture("/dialogs/"))
          br.probe.holdsDialogs = true
          let pid = try ctx.unwrap(Self.pageProcessID(br.handle), "\(engine) page's process")
          // Later than this script's own answer, which a WebKit page's dialog would otherwise hold up.
          _ = try await ctx.js(br.handle, "(setTimeout(function () { document.getElementById('prompt').click(); }, 200), true)")
          try await ctx.waitUntil("\(engine): prompt() is up", timeout: 5) { br.probe.heldDialogs.count == 1 }
          let held = br.probe.heldDialogs[0]
          let before = cancels.n
          held.onEngineCancel = { cancels.n += 1 }
          kill(pid, SIGKILL)
          try await ctx.waitUntil("\(engine): the page shows as crashed", timeout: 10) {
            br.state.isCrashed && !br.probe.renderTerminations.isEmpty
          }
          let gone = await ctx.poll(timeout: 5) { cancels.n == before + 1 }
          ctx.expect(gone, "\(engine): taken down when its process ended")
          held.respond(accept: true, text: "late")
          if gone { ctx.expectEqual(cancels.n, before + 1, "\(engine): an answer after that changes nothing") }
          let a = try ctx.fixture("/nav/a.html")
          br.handle.load(a)
          try await ctx.waitForLoad(br, url: a)
          ctx.expect(!br.state.isCrashed, "\(engine): it loads again")
        }
      }

      // MARK: Sandbox
      s.test("sandbox: pages run in Chromium's sandbox; a published build ignores --no-sandbox", requires: web) { ctx in
        _ = try await ctx.openBrowser(try ctx.fixture("/nav/a.html"))
        let renderers = E2EProcess.children(of: getpid()).map(ProcessCensus.arguments(of:)).filter { $0.contains("--type=renderer") }
        ctx.expect(!renderers.isEmpty, "renderer processes found")
        let unsandboxed = renderers.filter { args in args.contains("--no-sandbox") || !args.contains { $0.hasPrefix("--seatbelt-client=") } }
        let asked = ctx.runner.options.passthroughSwitches["no-sandbox"] != nil
        ctx.log("launched with --no-sandbox: \(asked); renderers: \(renderers.count), unsandboxed: \(unsandboxed.count)")
        #if DEBUG
        ctx.expectEqual(unsandboxed.count, asked ? renderers.count : 0, "a development build turns the sandbox off only when asked")
        #else
        ctx.expectEqual(unsandboxed.count, 0, "every renderer is sandboxed")
        #endif
      }

      // MARK: Engine log
      s.test("engine log: page addresses keep only their site in a published build, the whole address in a development build; private pages stay (private)") { ctx in
        @MainActor func site(_ address: String) -> String { DewEngineBootstrap.engineLogAddressForTesting(address, full: false) }
        let cases: [(String, String)] = [
          ("https://accounts.google.com/o/oauth2/auth?code=4/0Ab&state=xyz#frag", "https://accounts.google.com"),
          ("HTTPS://User:Secret@Example.COM:443/a", "https://example.com"),
          ("https://user:\(String(repeating: "a", count: 520))@host.example/x", "https://host.example"),
          ("http://127.0.0.1:8080/callback?token=1", "http://127.0.0.1:8080"),
          ("http://example.com:80/", "http://example.com"),
          ("http://[::1]:3000/x", "http://[::1]:3000"),
          ("wss://chat.example.com/socket?session=1", "wss://chat.example.com"),
          ("https://meet.google.com/", "https://meet.google.com"),
          ("https://example.com", "https://example.com"),
          ("chrome-extension://abcdefghijklmnopabcdefghijklmnop/popup.html?tab=3", "chrome-extension://abcdefghijklmnopabcdefghijklmnop"),
          ("chrome://extensions/?id=abc", "chrome://extensions"),
          ("file:///Users/someone/Documents/taxes.pdf", "file://"),
          ("data:text/html;base64,PGgxPmhpPC9oMT4=", "data:text/html"),
          ("data:,hello", "data:"),
          ("about:blank#top", "about:blank"),
          ("blob:https://site.example/1b2c-uuid", "blob:https://site.example"),
          ("view-source:https://site.example/page?q=1", "view-source:https://site.example"),
          ("mailto:someone@example.com", "mailto:"),
          ("javascript:alert(document.cookie)", "javascript:"),
          ("not a url", "(not a URL)"),
          ("", ""),
        ]
        for (address, expected) in cases {
          ctx.expectEqual(site(address), expected, "published form of \(address)")
          ctx.expectEqual(DewEngineBootstrap.engineLogAddressForTesting(address, full: true), address, "development form keeps \(address)")
        }
        for full in [false, true] {
          ctx.expectEqual(DewEngineBootstrap.engineLogAddressForTesting("https://example.com/a", private: true, full: full), "(private)",
                          "a private page's address (full=\(full))")
          ctx.expectEqual(DewEngineBootstrap.engineLogFileForTesting("/Users/someone/Downloads/x.pdf", private: true, full: full), "(private)",
                          "a private page's download (full=\(full))")
        }
        ctx.expectEqual(DewEngineBootstrap.engineLogFileForTesting("/Users/someone/Downloads/Bank statement.pdf", full: false), "(file).pdf", "published form of a download's file")
        ctx.expectEqual(DewEngineBootstrap.engineLogFileForTesting("/Users/someone/Downloads/README", full: false), "(file)", "a file without an extension")
        ctx.expectEqual(DewEngineBootstrap.engineLogFileForTesting("/Users/someone/Downloads/x.pdf", full: true), "/Users/someone/Downloads/x.pdf", "development form of a download's file")
        #if DEBUG
        ctx.expect(DewEngineBootstrap.engineLogKeepsFullAddresses, "a development build logs whole addresses")
        #else
        ctx.expect(!DewEngineBootstrap.engineLogKeepsFullAddresses, "a published build logs only sites")
        #endif
      }

      s.test("engine log: dew-engine.log rotates past its size limit, keeping one previous file; a page's console and whole failed addresses only in development builds",
             requires: web) { ctx in
        let dir = ctx.runner.options.dataDirectory.appendingPathComponent("Chromium", isDirectory: true)
        let log = dir.appendingPathComponent("dew-engine.log"), previous = dir.appendingPathComponent("dew-engine.previous.log")
        @MainActor func text(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
        @MainActor func size(_ url: URL) -> Int { ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? -1 }
        let br = try await ctx.openBrowser(try ctx.fixture("/nav/a.html"))
        let marker = "e2e-console-\(UUID().uuidString)"
        _ = try await ctx.js(br.handle, "(console.log(\(ctx.jsString(marker))), true)")
        _ = await ctx.poll(timeout: 0.5) { text(log).contains(marker) }
        #if DEBUG
        ctx.expect(text(log).contains(marker), "a development build logs the page's console")
        #else
        ctx.expect(!text(log).contains(marker), "a published build never logs a page's console")
        #endif

        // A failed load's address (OnLoadError): its query only in a development build.
        let refused = ctx.fixtures!.refusedOrigin ?? URL(string: "http://127.0.0.1:1/")!
        let secret = "e2e-secret-\(UUID().uuidString)"
        br.handle.load(URL(string: "/e2e-log?code=\(secret)#frag", relativeTo: refused)!.absoluteURL)
        try await ctx.waitUntil("connection refused", timeout: 15) { br.state.lastError?.code == -102 && !br.state.isLoading }
        let refusedSite = DewEngineBootstrap.engineLogAddressForTesting(refused.absoluteString, full: false)
        #if DEBUG
        ctx.expect(text(log).contains("code=\(secret)"), "a development build logs the whole failed address")
        #else
        ctx.expect(!text(log).contains(secret), "a published build never logs a failed address's query")
        ctx.expect(text(log).contains("OnLoadError -102 ") && text(log).contains(" \(refusedSite)\n"), "a published build logs the failed address's site", refusedSite)
        #endif

        let limit = 64 << 10
        DewEngineBootstrap.setEngineLogSizeLimitForTesting(limit)
        defer { DewEngineBootstrap.setEngineLogSizeLimitForTesting(0) }
        let filler = String(repeating: "x", count: 200)
        for i in 0..<800 { DewEngineBootstrap.engineLogForTesting("e2e rotation \(i) \(filler)") }   // ~180 KB: rotates twice
        ctx.expect(size(log) < limit, "the current file stays under the limit", "\(size(log)) bytes")
        ctx.expect(size(previous) >= limit - 300 && size(previous) < limit + 300, "one previous file of about the limit", "\(size(previous)) bytes")
        ctx.expect(text(log).contains("e2e rotation 799 "), "the newest line is in the current file")
        ctx.expect(!text(previous).contains("e2e rotation 0 "), "only one previous file is kept: the oldest lines are gone")
      }

      // MARK: Find, zoom, focus, keys
      // Both engines: a WebKit page counts with WebKit's private find (to 1001, "More than 1000").
      s.test("find: counts, ordinals, case sensitivity, >1000 matches, on a Chromium and a WebKit page", requires: web) { ctx in
        for engine in [PageEngine.chromium, .webkit] {
          let br = engine == .webkit ? try await WebKitPromptsE2ESuites.webKitPage(ctx, "/find/")
            : try await ctx.openBrowser(try ctx.fixture("/find/"))
          try await Self.findChecks(ctx, br, engine)
          br.handle.close(force: true)
        }
      }

      s.test("zoom: setZoomLevel changes CSS viewport; per-host scope recorded", requires: web) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/nav/a.html"))
        let w0 = try await ctx.js(br.handle, "innerWidth").double ?? 0
        br.handle.setZoomLevel(1)
        try await ctx.waitUntil("state.zoomLevel == 1", timeout: 5) { abs(br.state.zoomLevel - 1) < 0.01 }
        try await ctx.waitUntil("CSS viewport shrinks by 1.2×", timeout: 5) {
          let w1 = try await ctx.js(br.handle, "innerWidth").double ?? 0
          return abs(w1 - w0 / 1.2) < 3
        }
        let other = try await ctx.openBrowser(try ctx.fixture("/nav/b.html"), foreground: false)
        let otherZoom = other.state.zoomLevel
        ctx.metric("zoom.same_host_other_tab_level", otherZoom, unit: "level")
        ctx.log("HostZoomMap scope: another tab on the same host reports zoomLevel \(otherZoom) (per-host if 1)")
        br.handle.setZoomLevel(0)
        try await ctx.waitUntil("reset", timeout: 5) { abs(br.state.zoomLevel) < 0.01 }
      }

      s.test("focus: isEditableFocused tracks inputs, contenteditable, shadow DOM and iframes", requires: web) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/focus/editable.html"))
        br.handle.focusContent()
        let cases: [(String, Bool)] = [("#text", true), ("#button", false), ("#textarea", true), ("#plain", false), ("#ce", true),
                                       ("#checkbox", false), ("#password", true), ("#shadow-host", true), ("#frame-same", true), ("#frame-cross", true)]
        for (sel, editable) in cases {
          try await ctx.click(sel, in: br)
          try await ctx.waitUntil("\(sel) → isEditableFocused=\(editable)", timeout: 4) { br.state.isEditableFocused == editable }
        }
        try await ctx.click("#text", in: br)
        await E2EInput.type("Dew e2e", in: br.window)
        try await ctx.waitForJS(br.handle, "document.getElementById('text').value === 'Dew e2e'", timeout: 5)
      }

      s.test("keys: page-consumed keys are not reported as unhandled; others reach the app", requires: web.union([.foreground])) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/keys/"))
        br.handle.focusContent()
        try await ctx.click("h1", in: br)   // focus the page body (not editable)
        let before = br.probe.keyEvents.count
        await E2EInput.press("j", in: br.window)          // consumed by the page
        await E2EInput.press("x", in: br.window)          // not consumed
        await E2EInput.press("k", modifiers: .command, in: br.window)   // consumed
        await E2EInput.press("l", modifiers: .command, in: br.window)   // not consumed
        try await ctx.waitForJS(br.handle, "(window.__result.keyLog||[]).filter(e => e.type === 'keydown').length >= 4", timeout: 5)
        _ = await ctx.poll(timeout: 0.3) {
          br.probe.keyEvents.dropFirst(before).contains { $0.type == .keyDown && !$0.isPreDispatch && ($0.characters == "j" || $0.characters == "k") }
        }
        let ev = br.probe.keyEvents.dropFirst(before).filter { $0.type == .keyDown }
        let post = ev.filter { !$0.isPreDispatch }
        ctx.expect(!post.contains { $0.characters == "j" }, "consumed 'j' not reported as unhandled", "\(post.map(\.characters))")
        ctx.expect(post.contains { $0.characters == "x" }, "unconsumed 'x' reported as unhandled", "\(post.map(\.characters))")
        ctx.expect(!post.contains { $0.characters == "k" && $0.modifiers.contains(.command) }, "consumed ⌘K not reported")
        ctx.expect(post.contains { $0.characters == "l" && $0.modifiers.contains(.command) }, "unconsumed ⌘L reported (layer-behind)")
        let pre = ev.filter(\.isPreDispatch)
        ctx.log("pre-dispatch keyDowns: \(pre.map { $0.characters }) (all four expected if the engine delivers pre-dispatch)")
        ctx.expect(pre.count >= 4, "pre-dispatch sees every keyDown", "\(pre.count)")
      }

      s.test("keys: a shortcut whose key-up goes elsewhere doesn't eat that letter's next press in the page", requires: web.union([.foreground])) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/focus/editable.html"))
        br.handle.focusContent()
        try await ctx.click("#text", in: br)
        _ = try await ctx.js(br.handle, "(() => { window.__keys = []; for (const t of ['keydown', 'keypress', 'keyup']) addEventListener(t, e => __keys.push(t + ':' + e.key + (e.metaKey ? '+meta' : '')), true); return true })()")
        // The app takes ⌘L before the page (as the address bar's shortcut does) and the keyboard moves away from the page
        // before the key comes up: its key-up goes to the window, not the page.
        br.probe.handleKeys = { $0.isPreDispatch && $0.type == .keyDown && $0.characters == "l" && $0.modifiers.contains(.command) }
        ctx.onCleanup { br.probe.handleKeys = { _ in false } }
        let l = try ctx.unwrap(E2EInput.Key.character("l"), "key l")
        if let down = E2EInput.keyEvent(.keyDown, key: l, modifiers: .command, in: br.window) { E2EInput.dispatch(down) }
        await ctx.sleep(0.2)  // the key held a moment
        br.window.makeFirstResponder(nil)
        if let up = E2EInput.keyEvent(.keyUp, key: l, modifiers: .command, in: br.window) { E2EInput.dispatch(up) }
        await ctx.sleep(0.2)  // the key up reaches the page
        br.probe.handleKeys = { _ in false }
        try await ctx.click("#text", in: br)
        await E2EInput.type("hello", in: br.window)
        try await ctx.waitForJS(br.handle, "document.getElementById('text').value.length >= 4", timeout: 5)
        _ = await ctx.poll(timeout: 0.3) { (try? await ctx.js(br.handle, "document.getElementById('text').value").string) == "hello" }
        let value = try await ctx.js(br.handle, "document.getElementById('text').value").string
        let consumed = br.probe.keyEvents.contains { $0.isPreDispatch && $0.type == .keyDown && $0.characters == "l" && $0.modifiers.contains(.command) }
        let keys = try await ctx.js(br.handle, "__keys.join(' ')").string ?? ""
        ctx.log("⌘L taken before the page: \(consumed); the page saw: \(keys)")
        ctx.expect(consumed, "the app took ⌘L before the page")
        ctx.expectEqual(value, "hello", "every letter typed reaches the page")
        let lDown = keys.components(separatedBy: " ").filter { $0 == "keydown:l" }.count
        let lUp = keys.components(separatedBy: " ").filter { $0 == "keyup:l" }.count
        ctx.expect(lDown == 2 && lUp == 2, "each l the page gets comes up again (none left held)", "down=\(lDown) up=\(lUp)")
      }

      s.test("visibility: setVisible drives document.visibilityState per browser", requires: web) { ctx in
        let host = E2EBrowserWindow(title: "visibility")
        ctx.env.registerOwnWindow(host.window)
        ctx.onCleanup { host.close() }
        let half = NSRect(x: 0, y: 0, width: 540, height: 760)
        let a = try await ctx.openBrowser(try ctx.fixture("/tab", ["n": "1"]), in: host, name: "A", frame: half)
        let b = try await ctx.openBrowser(try ctx.fixture("/tab", ["n": "2"]), in: host, name: "B", frame: half.offsetBy(dx: 560, dy: 0))
        try await ctx.waitForJS(a.handle, "document.visibilityState === 'visible'")
        try await ctx.waitForJS(b.handle, "document.visibilityState === 'visible'")
        b.handle.setVisible(false)
        try await ctx.waitForJS(b.handle, "document.visibilityState === 'hidden'", timeout: 5)
        ctx.expectEqual(try await ctx.js(a.handle, "document.visibilityState").string, "visible", "A unaffected")
        b.handle.setVisible(true)
        b.handle.activate()
        try await ctx.waitForJS(b.handle, "document.visibilityState === 'visible'", timeout: 5)
      }

      s.test("theme: theme-color meta and page-top color", requires: web) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/theme/red.html"))
        func close(_ c: RGBA?, _ r: Double, _ g: Double, _ b: Double) -> Bool {
          guard let c else { return false }
          return abs(c.r - r) < 0.06 && abs(c.g - g) < 0.06 && abs(c.b - b) < 0.06
        }
        try await ctx.waitUntil("themeColor red", timeout: 5) { close(br.state.themeColor, 1, 0, 0) }
        for (path, r, g, b) in [("/theme/blue.html", 0.0, 0.0, 1.0)] {
          br.handle.load(try ctx.fixture(path))
          try await ctx.waitUntil("themeColor \(path)", timeout: 8) { close(br.state.themeColor, r, g, b) }
        }
        br.handle.load(try ctx.fixture("/theme/none.html"))
        // Sampled colors go through the display's color space: accept a wider tolerance, log exactness separately.
        func near(_ c: RGBA?, _ r: Double, _ g: Double, _ b: Double, _ tol: Double) -> Bool {
          guard let c else { return false }
          return abs(c.r - r) < tol && abs(c.g - g) < tol && abs(c.b - b) < tol
        }
        let noneOK = await ctx.poll(timeout: 8) { br.state.themeColor == nil && near(br.state.pageTopColor, 1, 0.8, 0, 0.3) }
        if noneOK && !close(br.state.pageTopColor, 1, 0.8, 0) {
          ctx.log("pageTopColor \(String(describing: br.state.pageTopColor)) for sRGB #ffcc00 — not sRGB-exact (display color space?)")
          ctx.metric("theme.page_top_blue_error", abs((br.state.pageTopColor?.b ?? 0) - 0), unit: "ratio")
        }
        ctx.expect(noneOK, "no theme-color → themeColor nil and page-top ≈ #ffcc00",
                   "themeColor=\(String(describing: br.state.themeColor)) pageTopColor=\(String(describing: br.state.pageTopColor))")
        br.handle.load(try ctx.fixture("/theme/dynamic.html"))
        try await ctx.waitUntil("dynamic theme-color → green", timeout: 8) { close(br.state.themeColor, 0, 1, 0) }
      }

      // MARK: Rendering (pixel checks need --in-process-gpu)
      s.test("render: reparented content paints in our window; default background is white; resize", requires: web.union([.inProcessGPU, .captures])) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/theme/red.html"))
        @MainActor func painted(_ what: String) async throws {
          _ = try await ctx.js(br.handle, "(window.__frames = 0, (function f() { window.__frames++; requestAnimationFrame(f) })(), true)")
          try await ctx.waitForJS(br.handle, "window.__frames > 2", timeout: 3)
          try await UISuites().windowAtRest(ctx, "\(what) drawn", in: br.window)
        }
        try await painted("the red page")
        let img = try ctx.unwrap(ctx.capture(br.window, "red-band"), "capture")
        let v = br.handle.view
        let band = E2ECapture.pixel(in: v, at: NSPoint(x: 100, y: v.isFlipped ? 40 : v.bounds.height - 40), image: img)
        ctx.expect(band?.close(to: E2ECapture.Pixel(hex: "ff0000"), tolerance: 20) ?? false, "top band is red", band?.description ?? "nil")
        br.handle.load(try ctx.fixture("/nav/persist.html"))
        try await ctx.waitForLoad(br, url: try ctx.fixture("/nav/persist.html"))
        try await painted("the unstyled page")
        let img2 = try ctx.unwrap(ctx.capture(br.window, "default-background"), "capture 2")
        let bg = E2ECapture.pixel(in: br.handle.view, at: NSPoint(x: br.handle.view.bounds.width - 30, y: 30), image: img2)
        ctx.expect(bg?.close(to: E2ECapture.Pixel(hex: "ffffff"), tolerance: 6) ?? false, "unstyled page background is white", bg?.description ?? "nil")
        let w0 = try await ctx.js(br.handle, "innerWidth").double ?? 0
        br.window.setContentSize(NSSize(width: 820, height: 600))
        let resized = await ctx.poll(timeout: 5) { ((try? await ctx.js(br.handle, "innerWidth").double) ?? 0) < w0 - 100 }
        let w1 = (try? await ctx.js(br.handle, "innerWidth").double) ?? -1
        ctx.expect(resized, "resize reached the page", "innerWidth \(w0) → \(w1); host view frame \(br.handle.view.frame), window content \(br.window.contentView?.frame.size ?? .zero)")
        ctx.capture(br.window, "after-resize")
      }

      // MARK: Extensions (probe loaded via --load-extension by scripts/run-e2e.sh)
      // The renderer helper keeps a page's user scripts per browser, while CEF makes a browser object there per page
      // view: here every navigation makes one, and the back-forward cache keeps the pages it holds with theirs. When the
      // cache let one go, the helper dropped the page's scripts with its object while the page stayed open (seen 7 times
      // in this test on main); a new page view's creation info put them back before each document here needed them,
      // so this guards the page's documents rather than reproducing a miss.
      s.test("user scripts: the password hook runs on every document, also after the back-forward cache let pages go", requires: web) { ctx in
        let f = ctx.fixtures!
        ctx.engine.setUserScripts(PageScripts.all + [PasswordsPageScript.userScript])
        ctx.onCleanup {
          let app = (NSApp.delegate as? AppDelegate)?.appState
          if let passwords = app?.passwords { passwords.onUserScriptsChanged() } else { ctx.engine.setUserScripts(PageScripts.all) }
        }
        let br = try await ctx.openBrowser(nil)   // about:blank, as every new page starts
        // Pages the back-forward cache keeps (more than it holds), each followed by a login page.
        var pages: [URL] = []
        for i in 0..<10 {
          pages.append(f.url("/bfcache", ["color": String(format: "%02x%02x%02x", 40 + i * 20, 80, 120), "n": "\(i)"]))
          if i % 3 == 2 { pages.append(f.url("/engine/login.html", ["n": "\(i)"])) }
        }
        pages.append(f.url("/engine/login.html", ["n": "last"]))
        var missing: [String] = []
        var logins = 0, loginsHeard = 0
        for (i, url) in pages.enumerated() {
          let heard = br.probe.scriptMessages.filter { $0.name == PasswordsPageScript.messageName && $0.body.contains("\"fields\"") }.count
          br.handle.load(url)
          try await ctx.waitForLoad(br, url: url)
          let hooked = (try? await ctx.js(br.handle, "typeof window.__dewPasswords === 'object'"))?.bool == true
          if !hooked { missing.append("\(i) \(url.path)") }
          if url.path.hasSuffix("login.html") {
            logins += 1
            // A login field found: the hook tells Dew (the title bar's key button).
            if await ctx.poll(timeout: 3, { br.probe.scriptMessages.filter { $0.name == PasswordsPageScript.messageName && $0.body.contains("\"fields\"") }.count > heard }) {
              loginsHeard += 1
            }
          }
          ctx.log("\(i) \(url.path): password hook \(hooked ? "in" : "MISSING")")
          await ctx.sleep(0.3)   // the cache lets a page go a moment after the next one commits
        }
        ctx.expect(missing.isEmpty, "the password hook ran on every document", "\(missing)")
        ctx.expectEqual(loginsHeard, logins, "every login page told Dew of its field")
      }

      // Sign-in boxes inside a page from the same site: a frame (and a popup) that starts on about:blank, which the page
      // touches, then loads a login form of the same origin. Blink can keep that about:blank window, script context
      // included, for the first page (no new context then); in this engine both get a new window (frames
      // made by the parser or by script, touched or not, sent by src, location.href or location.replace, and popups; also
      // with RenderDocument off), so the scripts come with the new context. This guards the outcome either way: probes
      // count the user scripts' runs on each Document object (an expando on `document`).
      s.test("user scripts: a same-site sign-in frame or popup that started on about:blank gets them once; the password hook fills the frame",
             requires: web) { ctx in
        let f = ctx.fixtures!
        let start = UserScript(name: "e2e-document-start", source: """
          (function () { var d = document; d.__dewStart = (d.__dewStart || 0) + 1; d.__dewStartURL = d.URL; })();
          """, injectionTime: .documentStart, allFrames: true)
        let end = UserScript(name: "e2e-document-end", source: "document.__dewEnd = (document.__dewEnd || 0) + 1;",
                             injectionTime: .documentEnd, allFrames: true)
        ctx.engine.setUserScripts(PageScripts.all + [PasswordsPageScript.userScript, start, end])
        ctx.onCleanup {
          let app = (NSApp.delegate as? AppDelegate)?.appState
          if let passwords = app?.passwords { passwords.onUserScriptsChanged() } else { ctx.engine.setUserScripts(PageScripts.all) }
        }
        let br = try await ctx.openBrowser(nil)
        let url = f.url("/cacheable/engine/same-site-frame.html")
        br.handle.load(url)
        try await ctx.waitForLoad(br, url: url)
        let frame = "document.getElementById('login')"
        try await ctx.waitForJS(br.handle, "(() => { const d = \(frame).contentDocument, w = \(frame).contentWindow;"
          + " return !!d && d.URL.endsWith('/frame-login.html') && d.readyState === 'complete'"
          + " && !!w && typeof w.__dewPasswords === 'object'; })()", timeout: 10)
        // Runs of the probes per document: the login frame's, its first about:blank one, the frame that stays blank, the page.
        let counts = """
          (() => { const d = \(frame).contentDocument, b = window.__loginBlankDocument,
              s = document.getElementById('blank').contentDocument;
            return [d.__dewStart || 0, d.__dewEnd || 0, b.__dewStart || 0, b.__dewEnd || 0, s.__dewStart || 0, s.__dewEnd || 0,
              document.__dewStart || 0, document.__dewEnd || 0].join(' '); })()
          """
        let once = "1 1 0 0 0 0 1 1"

        try await ctx.step("once in the frame's sign-in document, before its own scripts; never on about:blank") {
          let state = try await ctx.js(br.handle, """
            (() => { const w = \(frame).contentWindow, d = w.document;
              return { url: d.__dewStartURL || '', first: d.__firstScriptSaw, hook: typeof w.__dewPasswords,
                kept: w.__keptFromBlank === true }; })()
            """)
          ctx.log("frame: \(state.brief()) (kept: the about:blank window was kept for the login page)")
          ctx.expectEqual(try await ctx.js(br.handle, counts).string ?? "?", once,
                          "start/end runs: frame, its about:blank document, the blank frame, the page")
          ctx.expect(state.at("url").string?.hasSuffix("/frame-login.html") == true, "the scripts saw the frame's login document",
                     state.brief())
          ctx.expectEqual(state.at("first").int ?? -1, 1, "document-start scripts ran before the frame's first script")
          ctx.expectEqual(state.at("hook").string ?? "?", "object", "the password hook is in the frame")
        }

        try await ctx.step("the password hook tells Dew of the frame's field, and a fill reaches it") {
          let fields = { br.probe.scriptMessages.first { $0.name == PasswordsPageScript.messageName && !$0.isMainFrame
            && $0.body.contains("\"fields\"") } }
          let heard = await ctx.poll(timeout: 5) { fields() != nil }
          try ctx.require(heard, "the frame's login field was reported",
                          "\(br.probe.scriptMessages.filter { $0.name == PasswordsPageScript.messageName }.map(\.body))")
          let body = try ctx.unwrap(fields()?.body, "fields message")
          let object = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
          let token = try ctx.unwrap(object?["token"] as? String, "token")
          let origin = try ctx.unwrap(url.host.map { "\(url.scheme ?? "http")://\($0)\(url.port.map { ":\($0)" } ?? "")" }, "origin")
          // What the app sends for a chosen login: private exact-frame IPC straight to the reporting frame (no postMessage relay).
          let payload = PasswordsPageScript.DispatchPayload.fill(origin: origin, pageOrigin: origin, token: token,
                                                                 username: "e2e-user", password: "e2e-pass")
          _ = await br.handle.dispatchPasswordPayloadJSON(PasswordsPageScript.dispatchJSON(payload), token: token,
                                                          frameOrigin: origin, pageOrigin: origin)
          let filled = try await ctx.waitForJS(br.handle, "(() => { const d = \(frame).contentDocument;"
            + " return d.getElementById('u').value === 'e2e-user' && d.getElementById('p').value === 'e2e-pass'; })()", timeout: 5)
          ctx.expect(filled.truthy, "the frame's username and password were filled")
        }

        try await ctx.step("a same-site popup opened on about:blank, then sent to a login page: once there, never on about:blank") {
          let popup = try await ctx.js(br.handle, """
            (async () => {
              const w = window.open('', '_blank'); if (!w) return { error: 'no window' };
              const blank = w.document; blank.body.textContent = 'Loading the sign-in form…'; w.__keptFromBlank = true;
              w.location.href = new URL('frame-login.html?popup=1', location.href).href;
              for (let i = 0; i < 100; i++) {
                await new Promise(r => setTimeout(r, 100));
                const d = w.document;
                if (d && d.URL.includes('popup=1') && d.readyState === 'complete') {
                  const r = { runs: [d.__dewStart || 0, d.__dewEnd || 0, blank.__dewStart || 0, blank.__dewEnd || 0].join(' '),
                    first: d.__firstScriptSaw, hook: typeof w.__dewPasswords, kept: w.__keptFromBlank === true };
                  w.close();
                  return r;
                }
              }
              return { error: 'not loaded: ' + (w.document && w.document.URL) };
            })()
            """, userGesture: true, timeout: 15)
          ctx.log("popup: \(popup.brief())")
          ctx.expectEqual(popup.at("runs").string ?? popup.brief(), "1 1 0 0", "start/end runs: the popup's login document, its about:blank one")
          ctx.expectEqual(popup.at("first").int ?? -1, 1, "document-start scripts ran before the popup's first script")
          ctx.expectEqual(popup.at("hook").string ?? "?", "object", "the password hook is in the popup")
        }

        // `window.open` straight to a page of the opener's site (a site's "Sign in" pop-up): Blink keeps the pop-up's
        // initial empty window, script context included, for that page, so no new context comes for it. The scripts
        // run at its commit, so the pop-up has more than `window.dew`.
        try await ctx.step("a same-site popup window.open sends straight to a login page: once there, before its own scripts") {
          let popup = try await ctx.js(br.handle, """
            (async () => {
              const w = window.open(new URL('frame-login.html?popup=direct', location.href).href, '_blank', 'popup,width=480,height=560');
              if (!w) return { error: 'no window' };
              for (let i = 0; i < 100; i++) {
                await new Promise(r => setTimeout(r, 100));
                const d = w.document;
                if (d && d.URL.includes('popup=direct') && d.readyState === 'complete') {
                  await new Promise(r => setTimeout(r, 300));
                  const r = { runs: [d.__dewStart || 0, d.__dewEnd || 0].join(' '), first: d.__firstScriptSaw, hook: typeof w.__dewPasswords };
                  w.close();
                  return r;
                }
              }
              return { error: 'not loaded: ' + (w.document && w.document.URL) };
            })()
            """, userGesture: true, timeout: 15)
          ctx.log("direct popup: \(popup.brief())")
          ctx.expectEqual(popup.at("runs").string ?? popup.brief(), "1 1", "start/end runs on the popup's login document")
          ctx.expectEqual(popup.at("first").int ?? -1, 1, "document-start scripts ran before the popup's first script")
          ctx.expectEqual(popup.at("hook").string ?? "?", "object", "the password hook is in the popup")
        }

        try await ctx.step("not again after same-document navigations") {
          _ = try await ctx.js(br.handle, """
            (() => { const w = \(frame).contentWindow; w.history.pushState({}, '', '?pushed'); w.location.hash = 'moved';
              history.pushState({}, '', location.pathname + '?pushed'); location.hash = 'moved'; return true; })()
            """)
          _ = await ctx.poll(timeout: 0.5) { (try? await ctx.js(br.handle, counts).string) != once }
          ctx.expectEqual(try await ctx.js(br.handle, counts).string ?? "?", once, "runs after pushState and fragment changes")
        }

        try await ctx.step("not again when the page comes back from the back-forward cache") {
          let away = f.url("/bfcache", ["color": "305080"])
          br.handle.load(away)
          try await ctx.waitForLoad(br, url: away)
          await ctx.sleep(0.3)  // the page it left goes into the back-forward cache
          br.handle.goBack()
          try await ctx.waitUntil("back on the page", timeout: 10) { br.handle.state.url?.path == url.path && !br.handle.state.isLoading }
          let restored = await ctx.poll(timeout: 5) {
            (try? await ctx.js(br.handle, "window.__shows >= 2 && window.__persisted === true"))?.bool == true
          }
          try ctx.require(restored, "restored from the back-forward cache", "the page was loaded again instead")
          _ = await ctx.poll(timeout: 0.5) { (try? await ctx.js(br.handle, counts).string) != once }
          ctx.expectEqual(try await ctx.js(br.handle, counts).string ?? "?", once, "runs after the restore")
        }
      }

      // Scripts sharing a prelude (`UserScript.Prelude`), the way dew-passwords and dew-autofill share the field
      // detector: the renderer evaluates it once per document, on its own, right before the first of them, and one
      // script's error (a throw, a syntax error) stops neither the prelude nor the scripts after it. Probes count the
      // prelude's runs on each Document object and note the order things ran in.
      s.test("user scripts: a prelude shared by scripts runs once per document, before them; a failing script stops neither",
             requires: web) { ctx in
        let f = ctx.fixtures!
        let prelude = UserScript.Prelude(name: "e2e-prelude", source: """
          (function () { var d = document; d.__dewPrelude = (d.__dewPrelude || 0) + 1; d.__dewOrder = (d.__dewOrder || '') + 'p'; })();
          """)
        let throwing = UserScript(name: "e2e-prelude-throws", source: "document.__dewOrder += 'a'; throw new Error('e2e: a script failing');",
                                  injectionTime: .documentStart, allFrames: true, prelude: prelude)
        let broken = UserScript(name: "e2e-prelude-syntax", source: "document.__dewOrder += 'x'; (",
                                injectionTime: .documentStart, allFrames: true, prelude: prelude)
        let after = UserScript(name: "e2e-prelude-after", source: "document.__dewOrder += 'b' + (document.__dewPrelude || 0);",
                               injectionTime: .documentStart, allFrames: true, prelude: prelude)
        ctx.engine.setUserScripts(PageScripts.all + [throwing, broken, after, PasswordsPageScript.userScript, AutofillPageScript.userScript])
        ctx.onCleanup {
          let app = (NSApp.delegate as? AppDelegate)?.appState
          if let passwords = app?.passwords { passwords.onUserScriptsChanged() } else { ctx.engine.setUserScripts(PageScripts.all) }
        }
        let br = try await ctx.openBrowser(nil)
        let url = f.url("/cacheable/engine/same-site-frame.html")
        br.handle.load(url)
        try await ctx.waitForLoad(br, url: url)
        let frame = "document.getElementById('login')"
        try await ctx.waitForJS(br.handle, "(() => { const d = \(frame).contentDocument, w = \(frame).contentWindow;"
          + " return !!d && d.URL.endsWith('/frame-login.html') && d.readyState === 'complete'"
          + " && !!w && typeof w.__dewPasswords === 'object'; })()", timeout: 10)
        let state = """
          (() => { const w = \(frame).contentWindow, d = w.document;
            return [document.__dewPrelude || 0, document.__dewOrder || '-', d.__dewPrelude || 0, d.__dewOrder || '-',
              typeof window.__dewFields, typeof window.__dewPasswords, typeof window.__dewAutofill,
              typeof w.__dewFields, typeof w.__dewPasswords, typeof w.__dewAutofill].join(' '); })()
          """
        // p: the prelude, once; a: the throwing script; the syntax error runs nothing; b1: the script after them saw
        // one prelude run. Then the login and the address / card scripts, both on their one shared detector.
        ctx.expectEqual(try await ctx.js(br.handle, state).string ?? "?",
                        "1 pab1 1 pab1 object object object object object object",
                        "prelude runs and order (page, frame), then the detector and both hooks (page, frame)")
      }

      s.test("extensions: probe installed, content script + messaging; extension tab maps to our browser", requires: web) { ctx in
        let ext = try? await ctx.probeExtension()   // management API optional here: --load-extension loads the probe
        let br = try await ctx.openBrowser(try ctx.fixture("/extension/page.html"))
        let r = try await ctx.waitForJS(br.handle, "window.__result.csRan && window.__result.csResponse && window.__result", timeout: 10)
        // BrowserID is the engine id, not the extension tabId (Chrome SessionID): the mapping is
        // checked through the tab the extension sees — same URL, active in its window, and tabs.sendMessage reaches our page.
        let tabId = try ctx.unwrap(r["csResponse"]["tabId"].int, "sender.tab.id reported to the service worker")
        ctx.log("extension tabId \(tabId) ↔ BrowserID \(br.handle.id.rawValue)")
        try await ctx.click("#probe", in: br)
        let p = try await ctx.waitForJS(br.handle, "window.__result.probe", timeout: 25)
        let ours = p["all"].array?.first { $0["id"].int == tabId }
        ctx.expect(ours != nil, "tabs.query({}) lists the sender tab", p["all"].brief())
        ctx.expect(ours?["url"].string == br.state.url?.absoluteString, "the extension's tab has our page URL", "\(ours?["url"].brief() ?? "nil") vs \(br.state.url?.absoluteString ?? "nil")")
        ctx.expect(ours?["active"] == .bool(true), "the extension sees our tab as active", ours?.brief() ?? "nil")
        ctx.expect(p["exec"].array?.first == .string("Extension test page"), "scripting.executeScript works", p["exec"].brief())
        ctx.expect(p["sendToTab"]["pong"].string?.contains("/extension/page.html") ?? false, "tabs.sendMessage reaches our page", p["sendToTab"].brief())
        ctx.log("extension via ExtensionsController: \(ext.map { "\($0.name) \($0.id)" } ?? "unavailable (management API failed)")")
      }

      s.test("extensions: active tab follows activate() across two browsers", requires: web) { ctx in
        let host = E2EBrowserWindow(title: "ext-active")
        ctx.env.registerOwnWindow(host.window)
        ctx.onCleanup { host.close() }
        let a = try await ctx.openBrowser(try ctx.fixture("/extension/page.html", ["tab": "A"]), in: host, name: "A")
        let b = try await ctx.openBrowser(try ctx.fixture("/extension/page.html", ["tab": "B"]), in: host, name: "B")
        for (shown, hidden, label) in [(a, b, "A"), (b, a, "B"), (a, b, "A again")] {
          try await ctx.step("switch to \(label)") {
            // Like the shell: only the displayed browser's view is in the window (setVisible drives Chromium).
            hidden.handle.view.removeFromSuperview()
            host.host(shown.handle)
            hidden.handle.setVisible(false)
            shown.handle.setVisible(true)
            shown.handle.activate()
            await ctx.sleep(0.4)  // the visibility change reaches Chromium
            _ = try await ctx.js(shown.handle, "delete window.__result.probe, true")
            try await ctx.click("#probe", in: shown)
            let p = try await ctx.waitForJS(shown.handle, "window.__result.probe", timeout: 25)   // SW guards each query with 2–3 s timeouts
            // Compare by URL (each browser loads a distinct ?tab= query); BrowserID ≠ extension tabId by contract.
            let want = shown.handle.state.url?.absoluteString
            let lastFocused = p["lastFocused"].array?.first?["url"].string
            let current = p["cur"].array?.first?["url"].string
            ctx.expectEqual(lastFocused, want, "tabs.query({active,lastFocusedWindow}) = shown tab after switch to \(label)")
            ctx.expectEqual(current, want, "tabs.query({active,currentWindow}) = shown tab")
          }
        }
      }

      // Chromium patch 0018: device choosers (WebUSB, WebHID, Web Serial; Web Bluetooth goes the same way) reach the app,
      // which shows its own; Chromium's bubble went to the page's hidden ghost window.
      s.test("dialogs: device choosers are the app's (WebUSB, WebHID; patch 0018)", requires: web) { ctx in
        try ctx.requireSiteQuestionsPatch()
        let br = try await ctx.openBrowser(try ctx.fixture("/dialogs/devices.html"))
        var held: (any DeviceChooserRequest)?
        br.probe.onDeviceChooser = { held = $0 }
        ctx.onCleanup { held?.dismiss() }
        // Not Web Serial: its chooser also lists Bluetooth serial ports, and on a test Mac (no Bluetooth) IOBluetooth's
        // first use never returns on the main thread, in Chrome's chooser as in Dew's. Its chooser is the same code.
        for kind in ["usb", "hid"] {
          try await ctx.step(kind) {
            held = nil
            let before = br.probe.deviceChoosers.count
            try await ctx.click("#\(kind)", in: br)
            try await ctx.waitUntil("the app gets the \(kind) chooser", timeout: 10) { br.probe.deviceChoosers.count > before }
            let chooser = try ctx.unwrap(held, "chooser held")
            let state = chooser.state
            ctx.expect(!state.title.isEmpty && !state.okLabel.isEmpty, "Chromium's title and labels", "\(state)")
            chooser.cancel()
            let r = try await ctx.waitForJS(br.handle, "window.__result.\(kind)", timeout: 10)
            // WebUSB rejects (NotFoundError); WebHID resolves with no devices.
            let cancelled = kind == "hid" ? r["ok"].bool == true && r["value"].int == 0
                                          : r["ok"].bool == false && r["error"].string == "NotFoundError"
            ctx.expect(cancelled, "canceled: the page gets no device", r.brief())
          }
        }
      }

      // Chromium 158 refuses a file chooser when the page's top-level window is under 400×300 (FileChooserMinWindowSize).
      // Each engine browser is a window of its own sized to the page, so a narrow page got none; Dew turns the feature off
      // (`DewEngineCore`). The folder picker reaches the app too: as a folder with Chromium patch 0025, as a plain open without it
      // (CEF 158 has no SELECT_FOLDER case in its file dialog manager). Once the engine carries 0025 the modes are checked
      // as well; until then only that the app was asked.
      s.test("dialogs: a page under 400×300 opens a file chooser and a folder picker", requires: web) { ctx in
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dew-e2e-narrow-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        ctx.onCleanup { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("upload.txt")
        try Data("dew upload".utf8).write(to: file)
        let br = try await ctx.openBrowser(try ctx.fixture("/nav/a.html"), frame: NSRect(x: 0, y: 0, width: 300, height: 500))
        try await ctx.step("<input type=file>") {
          br.probe.fileChooserAnswer = [file]
          let pick = """
            new Promise(r => { const i = document.createElement('input'); i.type = 'file'; document.body.appendChild(i);
              i.addEventListener('change', async () => r(i.files.length ? i.files[0].name + ':' + await i.files[0].text() : 'none'));
              i.addEventListener('cancel', () => r('canceled')); i.click() })
            """
          ctx.expectEqual(try await ctx.js(br.handle, pick, userGesture: true).string, "upload.txt:dew upload", "the chosen file, readable")
          ctx.expectEqual(br.probe.fileChooserRequests, 1, "the app was asked for a file")
        }
        try await ctx.step("showDirectoryPicker()") {
          br.probe.fileChooserAnswer = nil   // canceled: AbortError, as when Chromium refused, but only after the app was asked
          let pick = "showDirectoryPicker().then(d => 'picked ' + d.name, e => e.name)"
          ctx.expectEqual(try await ctx.js(br.handle, pick, userGesture: true).string, "AbortError", "canceled")
          ctx.expectEqual(br.probe.fileChooserRequests, 2, "the app was asked for the folder picker too")
          if ctx.hasChromiumPatch("folder-pickers-ask-for-a-folder") {
            ctx.expectEqual(br.probe.fileChooserModes, [.open, .openFolder], "a file, then a folder (patch 0025)")
          }
        }
      }

      // A chooser or file question its page no longer asks (it went elsewhere) is withdrawn: the app takes it down and a
      // late answer does nothing.
      s.test("dialogs: a device chooser and a file question go when their page goes to another site (patch 0018)", requires: web) { ctx in
        try ctx.requireSiteQuestionsPatch()
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("dew-e2e-fsa-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: folder) }
        let page = try ctx.fixture("/dialogs/devices.html")
        // Another site: the same fixture server by another name.
        var other = try ctx.unwrap(URLComponents(url: try ctx.fixture("/dialogs/index.html"), resolvingAgainstBaseURL: false), "url")
        other.host = "localhost"
        let elsewhere = try ctx.unwrap(other.url, "other site")
        let br = try await ctx.openBrowser(page)
        let held = Held()
        br.probe.onDeviceChooser = { r in
          held.chooser = r
          r.onClose = { held.closed.append("chooser") }
        }
        br.probe.onFileAccess = { q in
          held.question = q
          q.onClose = { held.closed.append("question") }
        }
        br.probe.fileChooserAnswer = [folder]
        ctx.onCleanup { held.chooser?.dismiss(); held.question?.respond(.dismiss) }

        try await ctx.step("a device chooser") {
          try await ctx.click("#usb", in: br)
          try await ctx.waitUntil("the app gets the chooser", timeout: 10) { held.chooser != nil }
          br.handle.load(elsewhere)
          try await ctx.waitUntil("the chooser is withdrawn", timeout: 10) { held.closed.contains("chooser") }
          held.chooser?.select([0])   // late: does nothing (and nothing to crash on)
        }
        try await ctx.step("a file question") {
          br.handle.load(page)
          _ = try await ctx.waitForJS(br.handle, "window.__ready === true", timeout: 10)
          try await ctx.click("#folder", in: br)
          try await ctx.waitUntil("the app gets the question", timeout: 15) { held.question != nil }
          br.handle.load(elsewhere)
          try await ctx.waitUntil("the question is withdrawn", timeout: 10) { held.closed.contains("question") }
          held.question?.respond(.allow)   // late: does nothing
        }
        try await ctx.step("a file question when the page fails to load (an error page, no commit reported)") {
          held.question = nil
          held.closed.removeAll()
          br.handle.load(page)
          _ = try await ctx.waitForJS(br.handle, "window.__ready === true", timeout: 10)
          try await ctx.click("#folder", in: br)
          try await ctx.waitUntil("the app gets the question", timeout: 15) { held.question != nil }
          br.handle.load(try ctx.unwrap(URL(string: "http://127.0.0.1:1/"), "unreachable"))
          try await ctx.waitUntil("the question is withdrawn", timeout: 15) { held.closed.contains("question") }
        }
      }

      // Chromium patch 0018: File System Access asks in the app ("Let the site view files?", a folder a site can't
      // have); Chromium's tab-modal dialogs went to the hidden ghost window and the request waited forever.
      s.test("dialogs: a site's folder access is asked by the app (File System Access; patch 0018)", requires: web) { ctx in
        try ctx.requireSiteQuestionsPatch()
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("dew-e2e-fsa-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: folder.appendingPathComponent("a.txt"))
        try Data("b".utf8).write(to: folder.appendingPathComponent("b.txt"))
        ctx.onCleanup { try? fm.removeItem(at: folder) }
        let br = try await ctx.openBrowser(try ctx.fixture("/dialogs/devices.html"))
        var answer = FileAccessAnswer.allow
        br.probe.onFileAccess = { $0.respond(answer) }
        br.probe.fileChooserAnswer = [folder]
        try await ctx.step("allowed") {
          try await ctx.click("#folder", in: br)
          let r = try await ctx.waitForJS(br.handle, "window.__result.folder", timeout: 15)
          ctx.expect(r["ok"].bool == true, "showDirectoryPicker() resolves", r.brief())
          ctx.expectEqual(r["value"]["entries"].array?.compactMap(\.string), ["a.txt", "b.txt"], "the site reads the folder")
          let q = try ctx.unwrap(br.probe.fileAccessQuestions.last, "the app was asked")
          ctx.expect(q.kind == .access && q.files.first?.name == folder.lastPathComponent && q.files.first?.access == .read
                     && q.files.first?.isDirectory == true, "asked to let the site view the folder", "\(q.kind) \(q.files)")
        }
        try await ctx.step("not allowed") {
          // Another folder: this one's read access is the site's already, so only writing would be asked.
          let other = folder.appendingPathExtension("rw")
          try fm.createDirectory(at: other, withIntermediateDirectories: true)
          ctx.onCleanup { try? fm.removeItem(at: other) }
          br.probe.fileChooserAnswer = [other]
          answer = .deny
          _ = try await ctx.js(br.handle, "delete window.__result.folderrw, true")
          let asked = br.probe.fileAccessQuestions.count
          try await ctx.click("#folderrw", in: br)
          let r = try await ctx.waitForJS(br.handle, "window.__result.folderrw", timeout: 15)
          ctx.expect(r["ok"].bool == false, "showDirectoryPicker({mode: 'readwrite'}) fails", r.brief())
          ctx.expect(br.probe.fileAccessQuestions.count == asked + 1 && br.probe.fileAccessQuestions.last?.files.first?.access == .readwrite,
                     "asked to let the site edit the folder", "\(br.probe.fileAccessQuestions.map(\.files))")
        }
        try await ctx.step("a folder a site can't have") {
          answer = .deny
          br.probe.fileChooserAnswer = [fm.homeDirectoryForCurrentUser]
          _ = try await ctx.js(br.handle, "delete window.__result.folder, true")
          let asked = br.probe.fileAccessQuestions.count
          try await ctx.click("#folder", in: br)
          let r = try await ctx.waitForJS(br.handle, "window.__result.folder", timeout: 15)
          ctx.expect(r["ok"].bool == false && r["error"].string == "AbortError", "canceled: the picker fails", r.brief())
          ctx.expect(br.probe.fileAccessQuestions.count == asked + 1 && br.probe.fileAccessQuestions.last?.kind == .restrictedFolder,
                     "the app says the site can't have it", "\(br.probe.fileAccessQuestions.map(\.kind))")
        }
      }

      // Chromium patch 0025: CEF 158 had no case for SELECT_FOLDER, so a site's folder picker asked the app for a file
      // (FILE_DIALOG_OPEN) and Dew's panel couldn't choose a folder. The probe answers whatever it's asked, so the other
      // folder tests can't see the mode: this one checks it.
      s.test("dialogs: a folder picker asks the app for a folder, a file input for a file (patch 0025)", requires: web) { ctx in
        try ctx.requireSiteQuestionsPatch()
        try ctx.requireChromiumPatch("folder-pickers-ask-for-a-folder", "0025 (folder pickers ask for a folder)")
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("dew-e2e-fsa-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("a.txt")
        try Data("a".utf8).write(to: file)
        ctx.onCleanup { try? fm.removeItem(at: folder) }
        let br = try await ctx.openBrowser(try ctx.fixture("/dialogs/devices.html"))
        br.probe.onFileAccess = { $0.respond(.allow) }
        try await ctx.step("<input type=file>") {
          br.probe.fileChooserAnswer = [file]
          let asked = br.probe.fileChooserModes.count
          let pick = """
            new Promise(r => { const i = document.createElement('input'); i.type = 'file'; document.body.appendChild(i);
              i.addEventListener('change', () => r(i.files.length ? i.files[0].name : 'none'));
              i.addEventListener('cancel', () => r('canceled')); i.click() })
            """
          ctx.expectEqual(try await ctx.js(br.handle, pick, userGesture: true).string, "a.txt", "the page gets the file")
          ctx.expectEqual(Array(br.probe.fileChooserModes.dropFirst(asked)), [.open], "the app was asked for a file")
        }
        try await ctx.step("showDirectoryPicker()") {
          br.probe.fileChooserAnswer = [folder]
          let asked = br.probe.fileChooserModes.count
          try await ctx.click("#folder", in: br)
          let r = try await ctx.waitForJS(br.handle, "window.__result.folder", timeout: 15)
          ctx.expect(r["ok"].bool == true && r["value"]["name"].string == folder.lastPathComponent, "the page gets the folder", r.brief())
          ctx.expectEqual(Array(br.probe.fileChooserModes.dropFirst(asked)), [.openFolder], "the app was asked for a folder")
        }
      }

      s.test("extensions: action state + hosted popup reports the active tab", requires: web) { ctx in
        let ext: ExtensionInfo
        do { ext = try await ctx.probeExtension() } catch { try ctx.fail("ExtensionsController lists/loads the probe extension: \(error)") }
        let f = ctx.fixtures!
        await f.clearReport("ext.popup")
        let br = try await ctx.openBrowser(try ctx.fixture("/extension/page.html"))
        _ = try await ctx.waitForJS(br.handle, "window.__result.csRan", timeout: 10)
        let state = ctx.engine.extensions.actionState(ext.id, for: br.handle)
        ctx.expect(state?.hasPopup == true, "action has a popup", "\(String(describing: state))")
        ctx.expectEqual(state?.title, "Dew E2E Probe", "action title")
        let popup = try await ctx.engine.extensions.openAction(ext.id, for: br.handle, presentation: .hosted)
        let handle = try ctx.unwrap(popup, "hosted popup handle")
        let win = E2EBrowserWindow(title: "ext-popup", size: NSSize(width: 380, height: 300))
        ctx.env.registerOwnWindow(win.window)
        ctx.onCleanup { handle.close(force: true); win.close() }
        win.host(handle)
        win.window.orderFront(nil)
        handle.setVisible(true)
        try await ctx.waitUntil("popup reported to fixture server", timeout: 15) { await f.report("ext.popup") != .null }
        let r = await f.report("ext.popup")
        ctx.expect(r["cur"].array?.first?["url"].string?.contains("/extension/page.html") ?? false, "popup's active tab is the page", r.brief())
      }

      // An extension asks for the microphone from its own pages, as meeting recorders do: its popup (asked like a page),
      // its page in a tab (allowed there, the extension's origin keeps it, as in Chrome), then its offscreen document,
      // which can't ask and records only once the extension's origin is allowed.
      s.test("extensions: an extension's popup, tab page and offscreen document get the microphone it was allowed", requires: web) { ctx in
        try ctx.requireSystemMedia(["microphone"])
        let ext = try await ctx.micExtension()
        let origin = try ctx.unwrap(URL(string: "chrome-extension://\(ext.id)/"), "the extension's origin")
        ctx.engine.setContentSetting(.microphone, origin: origin, value: .default, profile: .shared)
        ctx.onCleanup { ctx.engine.setContentSetting(.microphone, origin: origin, value: .default, profile: .shared) }
        let page = try await ctx.openBrowser(origin.appendingPathComponent("page.html"))
        try await ctx.waitForJS(page.handle, "window.__result && window.__result.ready === true", timeout: 10)
        ctx.expectEqual(try await ctx.js(page.handle, "window.__state()").string, "prompt", "not allowed yet")

        // 1. Its popup asks like a page: the question names the extension's origin; refused, the popup hears so.
        let popupProbe = E2EBrowserProbe(name: "mic-popup")
        let popup = try ctx.unwrap(try await ctx.engine.extensions.openAction(ext.id, for: page.handle, presentation: .hosted),
                                   "hosted popup handle")
        popup.delegate = popupProbe
        let win = E2EBrowserWindow(title: "ext-mic-popup", size: NSSize(width: 300, height: 200))
        ctx.env.registerOwnWindow(win.window)
        ctx.onCleanup { popup.close(force: true); win.close() }
        win.host(popup)
        win.window.orderFront(nil)
        popup.setVisible(true)
        try await ctx.waitForJS(popup, "window.__result && window.__result.ready === true", timeout: 10)
        _ = try await ctx.js(popup, "(window.__ask(), true)", userGesture: true)
        let refused = try await ctx.waitForJS(popup, "window.__result.ask", timeout: 10)
        ctx.expectEqual(popupProbe.mediaRequests.map(\.kinds), [[.microphone]], "the popup's request is asked")
        ctx.expectEqual(popupProbe.mediaRequests.first?.origin?.absoluteString, origin.absoluteString, "named by the extension's origin")
        ctx.expectEqual(refused["error"].string, "NotAllowedError", "refused: the popup hears it")

        // 2. Its page in a tab: allowed, and the extension's origin keeps it (Chrome's permission says granted).
        page.probe.mediaDecision = { $0 }
        page.probe.remembers = true
        _ = try await ctx.js(page.handle, "(window.__ask(), true)", userGesture: true)
        let allowed = try await ctx.waitForJS(page.handle, "window.__result.ask", timeout: 20)
        ctx.log("tab page: \(allowed.brief()), requests \(page.probe.mediaRequests.map(\.kinds))")
        ctx.expect(allowed["ok"].bool == true, "the tab page gets the microphone", allowed.brief())
        ctx.expectEqual(try await ctx.js(page.handle, "window.__state()").string, "granted", "the extension's origin keeps the Allow")
        _ = try await ctx.js(page.handle, "(window.__result.ask = null, window.__ask(), true)", userGesture: true)
        let again = try await ctx.waitForJS(page.handle, "window.__result.ask", timeout: 20)
        ctx.expect(again["ok"].bool == true, "asked again: allowed", again.brief())
        ctx.expectEqual(page.probe.mediaRequests.count, 1, "not asked a second time")

        // 3. Its offscreen document records without a prompt of its own.
        _ = try await ctx.js(page.handle, "(window.__offscreen(), true)")
        let offscreen = try await ctx.waitForJS(page.handle, "window.__result.offscreen", timeout: 20)
        ctx.log("offscreen: \(offscreen.brief())")
        ctx.expect(offscreen["ok"].bool == true, "the offscreen document gets the microphone", offscreen.brief())

        // 4. And its popup, asked again, isn't asked: the origin has it.
        _ = try await ctx.js(popup, "(window.__result.ask = null, window.__ask(), true)", userGesture: true)
        let popupAgain = try await ctx.waitForJS(popup, "window.__result.ask", timeout: 20)
        ctx.expect(popupAgain["ok"].bool == true, "the popup gets it too", popupAgain.brief())
        ctx.expectEqual(popupProbe.mediaRequests.count, 1, "without asking again")

        // 5. A recorder's live track, taken while the popup was open, keeps recording once the popup and the tab page
        // have closed: Always allow doesn't end with the extension's pages, as Allow once does.
        ctx.onCleanup { await ctx.releaseOffscreenMicrophone(origin) }
        let hold = try await ctx.js(popup, "window.__hold()")
        ctx.expectEqual(hold["track"].string, "live", "the offscreen recorder holds a live track")
        popup.close(force: true)
        win.close()
        page.handle.close(force: true)
        let check = try await ctx.openBrowser(origin.appendingPathComponent("page.html"))
        try await ctx.waitForJS(check.handle, "window.__result && window.__result.ready === true", timeout: 10)
        _ = await ctx.poll(timeout: 3, interval: 0.3) { (try? await ctx.js(check.handle, "window.__track()").string) != "live" }
        ctx.expectEqual(try await ctx.js(check.handle, "window.__track()").string, "live", "the recorder's track stays live with the extension's pages closed")
        check.handle.close(force: true)
      }

      // Allow this time on an extension's page is Chrome's one-time grant for the extension's origin (patch 0033): its
      // offscreen recorder uses it while a page of the extension stays open, and it ends when the last one closes
      // (Chrome tracks one-time grants per origin, not per asking page). The extension's popup is one of its pages too.
      s.test("extensions: an extension's microphone allowed this time lasts while a page of the extension is open", requires: web) { ctx in
        try ctx.requireSystemMedia(["microphone"])
        try ctx.requireChromiumPatch("permission-allow-once", "0033 (Allow this time)")
        let ext = try await ctx.micExtension()
        let origin = try ctx.unwrap(URL(string: "chrome-extension://\(ext.id)/"), "the extension's origin")
        ctx.engine.setContentSetting(.microphone, origin: origin, value: .default, profile: .shared)
        ctx.onCleanup { ctx.engine.setContentSetting(.microphone, origin: origin, value: .default, profile: .shared) }
        let pageURL = origin.appendingPathComponent("page.html")

        /// A new page of the extension, in a tab, once it's ready.
        @MainActor func openPage() async throws -> E2EBrowser {
          let page = try await ctx.openBrowser(pageURL)
          try await ctx.waitForJS(page.handle, "window.__result && window.__result.ready === true", timeout: 10)
          return page
        }
        /// The extension's origin has no grant left: a new page of it reads "prompt", and its offscreen recorder is refused
        /// (a live track it held ends with the grant).
        @MainActor func expectGone(_ what: String, heldTrack: Bool = false) async throws {
          let check = try await openPage()
          try await ctx.waitUntil("\(what): the grant is gone", timeout: 8, poll: 0.3) {
            try await ctx.js(check.handle, "window.__state()").string == "prompt"
          }
          if heldTrack {
            try await ctx.waitUntil("\(what): the recorder's live track ends", timeout: 8, poll: 0.3) {
              try await ctx.js(check.handle, "window.__track()").string == "ended"
            }
          }
          _ = try await ctx.js(check.handle, "(window.__result.offscreen = null, window.__offscreen(), true)")
          let refused = try await ctx.waitForJS(check.handle, "window.__result.offscreen", timeout: 20)
          ctx.expectEqual(refused["error"].string, "NotAllowedError", "\(what): the offscreen recorder is refused")
          check.handle.close(force: true)
        }

        try await ctx.step("from its page in a tab: the offscreen recorder has it while the page is open, not after") {
          let page = try await openPage()
          page.probe.mediaDecision = { $0 }
          page.probe.remembers = false   // Allow this time
          _ = try await ctx.js(page.handle, "(window.__ask(), true)", userGesture: true)
          let allowed = try await ctx.waitForJS(page.handle, "window.__result.ask", timeout: 20)
          ctx.expect(allowed["ok"].bool == true, "the page gets the microphone", allowed.brief())
          ctx.expectEqual(page.probe.allowOnceOffered, [true], "Allow this time offered, as Chrome offers it")
          ctx.expectEqual(try await ctx.js(page.handle, "window.__state()").string, "granted", "granted for the extension")
          _ = try await ctx.js(page.handle, "(window.__offscreen(), true)")
          let offscreen = try await ctx.waitForJS(page.handle, "window.__result.offscreen", timeout: 20)
          ctx.expect(offscreen["ok"].bool == true, "the offscreen recorder gets it while the page is open", offscreen.brief())
          page.handle.close(force: true)
          try await expectGone("its page closed")
        }

        try await ctx.step("from its popup: the same, the popup being the page that's open") {
          let host = try await ctx.openBrowser(try ctx.fixture("/tab", ["n": "host"]))
          let probe = E2EBrowserProbe(name: "mic-popup-once")
          probe.mediaDecision = { $0 }
          probe.remembers = false
          let popup = try ctx.unwrap(try await ctx.engine.extensions.openAction(ext.id, for: host.handle, presentation: .hosted),
                                     "hosted popup handle")
          popup.delegate = probe
          let win = E2EBrowserWindow(title: "ext-mic-popup-once", size: NSSize(width: 300, height: 200))
          ctx.env.registerOwnWindow(win.window)
          ctx.onCleanup { popup.close(force: true); win.close() }
          win.host(popup)
          win.window.orderFront(nil)
          popup.setVisible(true)
          try await ctx.waitForJS(popup, "window.__result && window.__result.ready === true", timeout: 10)
          _ = try await ctx.js(popup, "(window.__ask(), true)", userGesture: true)
          let allowed = try await ctx.waitForJS(popup, "window.__result.ask", timeout: 20)
          ctx.expect(allowed["ok"].bool == true, "the popup gets the microphone", allowed.brief())
          ctx.expectEqual(probe.allowOnceOffered, [true], "Allow this time offered")
          _ = try await ctx.js(popup, "(window.__offscreen(), true)")
          let offscreen = try await ctx.waitForJS(popup, "window.__result.offscreen", timeout: 20)
          ctx.expect(offscreen["ok"].bool == true, "the offscreen recorder gets it while the popup is open", offscreen.brief())
          ctx.onCleanup { await ctx.releaseOffscreenMicrophone(origin) }
          let hold = try await ctx.js(popup, "window.__hold()")
          ctx.expectEqual(hold["track"].string, "live", "the offscreen recorder holds a live track")
          popup.close(force: true)
          win.close()
          try await expectGone("its popup closed", heldTrack: true)
        }
      }

      // Chrome keeps a site's camera / microphone answers when an extension is uninstalled (its uninstall clears the
      // extension's storage and cookies only), so the same extension installed again would have them. Dew clears them
      // for the extension's origin, Allow and Block alike: installed again, it asks again.
      s.test("extensions: an uninstalled extension's microphone answer goes with it, and installed again it asks again",
             requires: web) { ctx in
        try ctx.requireSystemMedia(["microphone"])
        var ext = try await ctx.micExtension()
        let origin = try ctx.unwrap(URL(string: "chrome-extension://\(ext.id)/"), "the extension's origin")
        ctx.engine.setContentSetting(.microphone, origin: origin, value: .default, profile: .shared)
        ctx.onCleanup { ctx.engine.setContentSetting(.microphone, origin: origin, value: .default, profile: .shared) }
        for (answer, allowed, state) in [("Always allow", true, "granted"), ("Never allow", false, "denied")] {
          try await ctx.step("\(answer), then uninstalled and installed again") {
            let page = try await ctx.openBrowser(origin.appendingPathComponent("page.html"))
            try await ctx.waitForJS(page.handle, "window.__result && window.__result.ready === true", timeout: 10)
            page.probe.mediaDecision = { allowed ? $0 : [] }
            page.probe.remembers = true
            _ = try await ctx.js(page.handle, "(window.__ask(), true)", userGesture: true)
            _ = try await ctx.waitForJS(page.handle, "window.__result.ask", timeout: 20)
            ctx.expectEqual(try await ctx.js(page.handle, "window.__state()").string, state, "\(answer) kept for the extension")
            page.handle.close(force: true)

            try await ctx.engine.extensions.uninstall(ext.id)
            ext = try await ctx.micExtension()
            ctx.expectEqual(URL(string: "chrome-extension://\(ext.id)/"), origin, "installed again with the same id")
            // Its own setting gone, the profile's default applies (Ask).
            let now = ctx.engine.contentSetting(.microphone, origin: origin, profile: .shared)
            ctx.expect(now != .allow && now != .block, "\(answer) cleared", "\(now)")
            let again = try await ctx.openBrowser(origin.appendingPathComponent("page.html"))
            try await ctx.waitForJS(again.handle, "window.__result && window.__result.ready === true", timeout: 10)
            ctx.expectEqual(try await ctx.js(again.handle, "window.__state()").string, "prompt", "not decided any more")
            again.probe.mediaDecision = { _ in [] }
            _ = try await ctx.js(again.handle, "(window.__ask(), true)", userGesture: true)
            _ = try await ctx.waitForJS(again.handle, "window.__result.ask", timeout: 20)
            ctx.expectEqual(again.probe.mediaRequests.map(\.kinds), [[.microphone]], "asked again")
            again.handle.close(force: true)
          }
        }
      }

      // Chromium patch 0064: CEF makes each Dew page a Chrome "popup" window, so a service worker asking for normal
      // windows (getAll / getLastFocused with windowTypes, tabs.query's windowType) didn't find the person's pages. With
      // it Chrome calls them normal, and an unsized window.open's page too; a site's pop-up window (a window's features)
      // and Dew's hosted popup stay popups, as in Chrome.
      s.test("extensions: a service worker sees Dew's pages as normal windows, popups as popups (patch 0064)",
             requires: web) { ctx in
        let ext = try await ctx.probeExtension()
        let br = try await ctx.openBrowser(try ctx.fixture("/extension/page.html", ["tab": "windowtypes"]))
        _ = try await ctx.waitForJS(br.handle, "window.__result.csRan", timeout: 10)
        var children: [String: E2EBrowser] = [:]
        br.probe.onChild = { c in
          let name = c.disposition == .newPopup ? "sized" : "unsized"
          children[name] = ctx.adoptChild(c, name: name)
        }
        let sized = try ctx.fixture("/extension/page.html", ["tab": "sized"]).absoluteString
        let unsized = try ctx.fixture("/extension/page.html", ["tab": "unsized"]).absoluteString
        _ = try await ctx.js(br.handle, "(window.open(\(ctx.jsString(sized)), 'sized', 'width=480,height=360'), true)", userGesture: true)
        _ = try await ctx.js(br.handle, "(window.open(\(ctx.jsString(unsized))), true)", userGesture: true)
        try await ctx.waitUntil("the two pages it opened", timeout: 10) { children.count == 2 }
        br.handle.activate()
        let popup = try ctx.unwrap(try await ctx.engine.extensions.openAction(ext.id, for: br.handle, presentation: .hosted),
                                   "hosted popup handle")
        let win = E2EBrowserWindow(title: "ext-windowtypes", size: NSSize(width: 380, height: 300))
        ctx.env.registerOwnWindow(win.window)
        ctx.onCleanup { popup.close(force: true); win.close() }
        win.host(popup)
        win.window.orderFront(nil)
        popup.setVisible(true)
        var r = JSONValue.null
        try await ctx.waitUntil("the worker sees the hosted popup's window", timeout: 15, poll: 0.5) {
          r = try await ctx.askProbe(br, "window-types")
          return !(r["popupWindows"].array ?? []).isEmpty
        }
        var opened: [String: JSONValue] = [:]
        for (name, child) in children {
          _ = try await ctx.waitForJS(child.handle, "window.__result.csRan", timeout: 10)
          opened[name] = try await ctx.askProbe(child, "window-types")
        }
        ctx.log("worker, the page: \(r.brief())")
        ctx.log("worker, sized window.open: \(opened["sized"]?.brief() ?? "-"); unsized: \(opened["unsized"]?.brief() ?? "-")")
        try ctx.requireChromiumPatch("dew-pages-are-normal-windows", "0064 (Dew's pages are normal windows to extensions)")
        let windowID = r["windowId"].int, tabID = r["tabId"].int
        ctx.expect(r["type"].string == "normal", "windows.get: the page's window is normal", r.brief())
        ctx.expect(r["normal"].array?.contains { $0.int == windowID } ?? false,
                   "windows.getAll({windowTypes: ['normal']}) lists the page's window", r.brief())
        ctx.expect(r["lastFocusedNormal"].int == windowID, "getLastFocused({windowTypes: ['normal']}) is the page's window", r.brief())
        ctx.expect(r["normalTabs"].array?.contains { $0.int == tabID } ?? false, "tabs.query({windowType: 'normal'}) has the page", r.brief())
        ctx.expect(r["popupWindows"].array?.allSatisfy { $0["type"].string == "popup" } ?? false,
                   "the hosted popup's own window stays a popup", r.brief())
        ctx.expect(opened["unsized"]?["type"].string == "normal", "an unsized window.open's page is normal", opened["unsized"]?.brief() ?? "")
        ctx.expect(opened["sized"]?["type"].string == "popup", "a site's pop-up window stays a popup", opened["sized"]?.brief() ?? "")
      }

      // Chromium patch 0017: a click on an action that has no popup for the page runs it as Chrome's toolbar does
      // (activeTab, then action.onClicked); Chromium refused it without a toolbar, and the engine threw.
      s.test("extensions: a popup-less action runs action.onClicked for the page (patch 0017)", requires: web) { ctx in
        try ctx.requireExtensionActionPatch()
        let ext = try await ctx.probeExtension()
        let f = ctx.fixtures!
        await f.clearReport("ext.actionClicked")
        let br = try await ctx.openBrowser(try ctx.fixture("/extension/page.html", ["tab": "clicked"]))
        _ = try await ctx.waitForJS(br.handle, "window.__result.csRan", timeout: 10)
        let set = try await ctx.askProbe(br, "set-popup", ["popup": ""])
        ctx.expect(set["error"] == .null, "setPopup('') for the page", set.brief())
        let popup = try await ctx.engine.extensions.openAction(ext.id, for: br.handle, presentation: .hosted)
        ctx.expect(popup == nil, "no popup opens for a popup-less action")
        popup?.close(force: true)
        try await ctx.waitUntil("action.onClicked reported", timeout: 15) { await f.report("ext.actionClicked") != .null }
        let r = await f.report("ext.actionClicked")
        ctx.expect(r["url"].string?.contains("tab=clicked") ?? false, "action.onClicked got the page's tab", r.brief())
      }

      // Chromium patch 0017: chrome.action.openPopup() asks the app (Dew's browser windows are never key, so Chrome
      // refused it: "Cannot show popup for an inactive window"); the popup is Dew's hosted one, for the page in front.
      s.test("extensions: chrome.action.openPopup() asks the app and opens its popup for the page (patch 0017)", requires: web) { ctx in
        try ctx.requireExtensionActionPatch()
        let ext = try await ctx.probeExtension()
        let f = ctx.fixtures!
        let br = try await ctx.openBrowser(try ctx.fixture("/extension/page.html", ["tab": "openpopup"]))
        _ = try await ctx.waitForJS(br.handle, "window.__result.csRan", timeout: 10)
        br.handle.activate()
        let previous = ctx.engine.extensions.onPopupRequest
        let win = E2EBrowserWindow(title: "ext-openpopup", size: NSSize(width: 380, height: 300))
        ctx.env.registerOwnWindow(win.window)
        let requests = Requests()
        ctx.onCleanup {
          ctx.engine.extensions.onPopupRequest = previous
          requests.popups.forEach { $0.close(force: true) }
          win.close()
        }
        ctx.engine.extensions.onPopupRequest = { [weak br] id, tab, open in
          requests.asked.append((id, tab === br?.handle))
          guard requests.accept else { return false }
          Task { @MainActor in
            guard let popup = await open() else { return }
            requests.popups.append(popup)
            win.host(popup)
            win.window.orderFront(nil)
            popup.setVisible(true)
          }
          return true
        }
        try await ctx.step("refused by the app") {
          let r = try await ctx.askProbe(br, "open-popup")
          ctx.expect(r["error"].string?.contains("inactive window") ?? false, "openPopup() fails as for a window not in front", r.brief())
          ctx.expect(requests.asked.count == 1 && requests.asked.first?.0 == ext.id && requests.asked.first?.1 == true,
                     "the app was asked for the probe, for the page", "\(requests.asked)")
        }
        try await ctx.step("shown by the app") {
          requests.accept = true
          await f.clearReport("ext.popup")
          let r = try await ctx.askProbe(br, "open-popup")
          ctx.expect(r["opened"].bool == true, "openPopup() resolves once the popup is there", r.brief())
          ctx.expectEqual(requests.popups.count, 1, "one popup opened")
          try await ctx.waitUntil("popup reported to fixture server", timeout: 15) { await f.report("ext.popup") != .null }
          let p = await f.report("ext.popup")
          ctx.expect(p["cur"].array?.first?["url"].string?.contains("tab=openpopup") ?? false, "popup's active tab is the page", p.brief())
        }
      }

      // A desktop app (1Password, Bitwarden, …) registers its native messaging host only with browsers it knows. Here
      // a fixture "Chrome" folder holds the registration; NativeMessagingHostSync must make it reachable, and remove it
      // again with its source, without touching a registration Dew didn't write.
      s.test("extensions: native messaging reaches a host registered only with another browser", requires: web) { ctx in
        let ext = try await ctx.probeExtension()
        let sync = try ctx.unwrap(EngineWiring.nativeMessagingHosts, "native messaging host sync runs with the engine")
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("dew-e2e-nmh-\(UUID().uuidString)", isDirectory: true)
        let source = tmp.appendingPathComponent("Chrome/NativeMessagingHosts", isDirectory: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        let original = sync.registry
        let destination = original.destination
        // Unique names: nothing else in the profile is touched, and a leftover from an aborted run can't interfere.
        let suffix = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(12)
        let hostName = "com.dewbrowser.macos.e2e_echo_\(suffix)"
        let userFile = destination.appendingPathComponent("com.dewbrowser.macos.e2e_user_\(suffix).json")
        // The test drives sync() itself: no activation sync may run with the fixture sources in between.
        sync.syncsOnActivation = false
        ctx.onCleanup {
          sync.registry = original
          _ = await sync.sync()
          sync.syncsOnActivation = true
          try? fm.removeItem(at: userFile)
          try? fm.removeItem(at: tmp)
        }
        let executable = tmp.appendingPathComponent("echo-host")
        try E2EContext.echoNativeHost.write(to: executable, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let manifest: [String: Any] = ["name": hostName, "description": "Dew E2E echo host", "path": executable.path, "type": "stdio",
                                       "allowed_origins": ["chrome-extension://\(ext.id)/"]]
        try JSONSerialization.data(withJSONObject: manifest).write(to: source.appendingPathComponent(hostName + ".json"))
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["name": "com.dewbrowser.macos.e2e_user_\(suffix)", "description": "registered by hand", "path": executable.path,
                                                    "type": "stdio", "allowed_origins": ["chrome-extension://\(ext.id)/"]]).write(to: userFile)
        // The fixture folder first, then the real ones, so other registrations in the profile stay as they are.
        sync.registry.sources = [.init(name: "E2E Chrome", directory: source)] + original.sources

        let br = try await ctx.openBrowser(try ctx.fixture("/extension/page.html"))
        _ = try await ctx.waitForJS(br.handle, "window.__result.csRan", timeout: 10)
        try await ctx.step("not registered with Dew: Chromium can't find the host") {
          let r = try await ctx.askNativeHost(br, hostName)
          ctx.expect(r["port"]["error"].string?.contains("not found") ?? false, "connectNative fails before the import", r.brief())
        }
        try await ctx.step("import from the other browser's folder") {
          let report = await sync.sync()
          ctx.expectEqual(report.registered[hostName], source.appendingPathComponent(hostName + ".json").path, "host registered from the Chrome folder")
          ctx.expect(report.errors.isEmpty, "no sync errors", report.errors.joined(separator: "; "))
        }
        try await ctx.step("extension ↔ host round trips") {
          let r = try await ctx.askNativeHost(br, hostName)
          ctx.expectEqual(r["port"]["acked"].string, "port", "connectNative: extension → host → extension → host on one port")
          ctx.expectEqual(r["oneShot"]["echo"].string, "one-shot", "sendNativeMessage round trip")
          ctx.expectEqual(r["port"]["origin"].string, "chrome-extension://\(ext.id)/", "the host is told which extension connected")
          // Desktop apps that check the browser (1Password) look at the process that launched the host: Dew itself.
          ctx.expectEqual(r["port"]["parentPid"].int, Int(getpid()), "Dew's own process launched the host")
        }
        try await ctx.step("source removed: Dew's copy goes too") {
          try fm.removeItem(at: source.appendingPathComponent(hostName + ".json"))
          let report = await sync.sync()
          ctx.expect(report.removed.contains(hostName), "managed copy removed", "\(report.removed)")
          ctx.expect(!fm.fileExists(atPath: destination.appendingPathComponent(hostName + ".json").path), "no manifest left for the host")
          ctx.expect(fm.fileExists(atPath: userFile.path), "a registration Dew didn't write is kept")
          let r = try await ctx.askNativeHost(br, hostName)
          ctx.expect(r["port"]["error"].string?.contains("not found") ?? false, "connectNative fails again", r.brief())
        }
      }

      // MARK: Crash recovery & lifecycle
      s.test("crash: renderer crash → isCrashed/renderProcessTerminated → recovers on load", requires: web) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/nav/a.html"))
        // DevTools' Page.crash: chrome://crash fails like any Chromium page (`DewBlockedPages.h`). Not awaited: the
        // renderer never answers.
        let handle = br.handle
        Task { @MainActor in _ = await DewEngineBootstrap.devTools(handle, method: "Page.crash", params: nil) }
        let crashStart = Date().addingTimeInterval(-1)
        defer {
          // The renderer crash is intended: acknowledge renderer reports of this window (written up to ~20 s later)
          // so the in-app and the script-level crash scans don't count it. Nothing is ever deleted.
          ctx.runner.acknowledgeRendererCrashes(from: crashStart, to: Date().addingTimeInterval(25))
        }
        let crashed = await ctx.poll(timeout: 8) { br.state.isCrashed || !br.probe.renderTerminations.isEmpty }
        ctx.expect(crashed, "the renderer crashed")
        guard crashed else { return }
        _ = await ctx.poll(timeout: 2) { br.state.isCrashed && !br.probe.renderTerminations.isEmpty }   // two callbacks, one after the other
        ctx.expect(br.state.isCrashed, "state.isCrashed")
        ctx.expect(!br.probe.renderTerminations.isEmpty, "renderProcessTerminated delivered", "\(br.probe.renderTerminations)")
        let a = try ctx.fixture("/nav/b.html")
        br.handle.load(a)
        try await ctx.waitForLoad(br, url: a)
        ctx.expectEqual(br.state.title, "Nav B", "page works after crash")
        ctx.expect(!br.state.isCrashed, "isCrashed cleared")
      }

      // MARK: Not responding (CEF's hang monitor)
      s.test("hang: a page stuck in its script is reported, never in Chrome's dialog; waiting asks again 15 s on; ending its renderer reports it gone; a reload brings it back with its history",
             timeout: 150, requires: web) { ctx in
        let a = try ctx.fixture("/nav/a.html")
        let br = try await ctx.openBrowser(a)
        let stuck = try ctx.fixture("/stuck/index.html")
        br.handle.load(stuck)
        try await ctx.waitForLoad(br, url: stuck)
        let crashStart = Date().addingTimeInterval(-1)
        // Ending the stuck renderer is intended: a report it may leave (written up to ~20 s later) isn't a finding.
        ctx.onCleanup { ctx.runner.acknowledgeRendererCrashes(from: crashStart, to: Date().addingTimeInterval(25)) }
        let point = try await ctx.windowPoint(for: "#target", in: br)
        let windows = Set(NSApp.windows.map(ObjectIdentifier.init))
        _ = try await ctx.js(br.handle, "stickFor(0)")
        await ctx.sleep(0.3)  // the page's loop starts (on a 50 ms timer)
        let stuckAt = Date()
        // An input the page never takes starts the hang monitor.
        await E2EInput.click(at: point, in: br.window)
        try await ctx.waitUntil("reported not responding", timeout: 30) { !br.probe.unresponsive.isEmpty }
        let first = br.probe.unresponsive[0]
        let firstAfter = first.at.timeIntervalSince(stuckAt)
        ctx.metric("hang.first_report", firstAfter * 1000)
        ctx.expect(firstAfter > 12, "after the hang delay (15 s), not before", "\(firstAfter) s")
        _ = await ctx.poll(timeout: 0.5) {
          NSApp.windows.contains { !windows.contains(ObjectIdentifier($0)) && String(describing: type(of: $0)).contains("NativeWidget") }
        }
        // Chrome's dialogs are views widgets (NativeWidgetMacNSWindow); CEF's own browser windows are CefNSWindow.
        let opened = NSApp.windows.filter { !windows.contains(ObjectIdentifier($0)) }.map { String(describing: type(of: $0)) }
        ctx.log("windows opened meanwhile: \(opened)")
        ctx.expect(!opened.contains { $0.contains("NativeWidget") }, "Chrome's own dialog never opened", "\(opened)")
        first.request.wait()
        let waitedAt = Date()
        try await ctx.waitUntil("reported again, still stuck", timeout: 30) { br.probe.unresponsive.count >= 2 }
        let again = br.probe.unresponsive[1].at.timeIntervalSince(waitedAt)
        ctx.metric("hang.second_report", again * 1000)
        ctx.expect(again > 12 && again < 22, "about 15 s after waiting", "\(again) s")
        ctx.expect(br.probe.renderTerminations.isEmpty && !br.state.isCrashed, "waiting ended nothing")
        br.probe.unresponsive[1].request.terminate()
        try await ctx.waitUntil("its renderer ended", timeout: 10) { !br.probe.renderTerminations.isEmpty }
        ctx.log("ended: \(br.probe.renderTerminations)")
        ctx.expect(br.state.isCrashed, "state.isCrashed")
        br.handle.reload(ignoringCache: false)
        try await ctx.waitForLoad(br, url: stuck)
        ctx.expect(!br.state.isCrashed, "back in place")
        ctx.expect(br.state.canGoBack, "with its history")
        br.handle.goBack()
        try await ctx.waitForLoad(br, url: a)
      }

      s.test("hang: a click whose own handler sticks is reported; ending a stuck renderer tells every page in it it was ended, not crashed",
             timeout: 120, requires: web) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/stuck/index.html"))
        let crashStart = Date().addingTimeInterval(-1)
        ctx.onCleanup { ctx.runner.acknowledgeRendererCrashes(from: crashStart, to: Date().addingTimeInterval(25)) }
        var child: E2EBrowser?
        br.probe.onChild = { c in child = ctx.adoptChild(c, name: "same-site") }
        // A page it opens keeps it as its opener: same site, same browsing context group, the same renderer.
        _ = try await ctx.js(br.handle, "(window.open('/nav/b.html'), true)", userGesture: true)
        try await ctx.waitUntil("the page it opened", timeout: 10) { child != nil }
        let other = try ctx.unwrap(child, "opened page")
        try await ctx.waitForLoad(other, url: try ctx.fixture("/nav/b.html"))
        let pids = await br.handle.rendererProcessIDs(), otherPIDs = await other.handle.rendererProcessIDs()
        ctx.log("renderers: \(pids), opened page \(otherPIDs)")
        if Set(pids).isDisjoint(with: otherPIDs) { try ctx.envBlocked("the two pages got separate renderers") }
        let point = try await ctx.windowPoint(for: "#freeze", in: br)
        // The page answers until this click: its `click` handler is what sticks.
        let clickedAt = Date()
        await E2EInput.click(at: point, in: br.window)
        try await ctx.waitUntil("reported not responding", timeout: 30) { !br.probe.unresponsive.isEmpty }
        let after = br.probe.unresponsive[0].at.timeIntervalSince(clickedAt)
        ctx.metric("hang.click_freezes_report", after * 1000)
        ctx.expect(after > 12, "after the hang delay", "\(after) s")
        br.probe.unresponsive[0].request.terminate()
        try await ctx.waitUntil("both pages' renderer ended", timeout: 10) {
          !br.probe.renderTerminations.isEmpty && !other.probe.renderTerminations.isEmpty
        }
        ctx.expectEqual(br.probe.renderTerminations, [RenderTermination.endedStuck], "the stuck page: ended, not crashed")
        ctx.expectEqual(other.probe.renderTerminations, [RenderTermination.endedStuck], "the other page in it: ended, not crashed")
      }

      s.test("hang: a stuck page that gets going again is reported responsive", timeout: 90, requires: web) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/stuck/index.html"))
        let point = try await ctx.windowPoint(for: "#target", in: br)
        _ = try await ctx.js(br.handle, "stickFor(22000)")
        await ctx.sleep(0.3)  // the page's loop starts (on a 50 ms timer)
        await E2EInput.click(at: point, in: br.window)
        try await ctx.waitUntil("reported not responding", timeout: 30) { !br.probe.unresponsive.isEmpty }
        try await ctx.waitUntil("reported responsive once its script ends", timeout: 20) { br.probe.responsiveReports > 0 }
        ctx.expect(br.probe.renderTerminations.isEmpty, "nothing ended")
        let ended = try await ctx.js(br.handle, "window.__result.busyEnded || 0")
        ctx.expect((ended.double ?? 0) > 0, "the page ran on", ended.brief())
      }

      // A renderer whose main thread is busy doesn't answer the page's renderer lookup in time; it's still listed (the
      // flight recorder names the busiest renderer from these).
      s.test("hang: a page whose main frame or cross-site frame is stuck still lists that frame's renderer",
             timeout: 90, requires: web) { ctx in
        let fixtures = try ctx.unwrap(ctx.fixtures, "fixture server")
        // Another site, not only another origin: the fixtures' other port on 127.0.0.1 would share the page's renderer.
        var other = try ctx.unwrap(fixtures.altOrigin.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }, "other origin")
        other.host = "localhost"
        other.path = "/stuck/index.html"
        let frameURL = try ctx.unwrap(other.url, "the frame's address")
        let br = try await ctx.openBrowser(try ctx.fixture("/stuck/index.html"))
        _ = try await ctx.js(br.handle, """
          (addEventListener('message', e => { if (e.data && e.data.stuckFrameReady) window.__frameReady = true; }),
           document.body.appendChild(Object.assign(document.createElement('iframe'), {id: 'other', src: \(ctx.jsString(frameURL.absoluteString))})),
           true)
          """)
        try await ctx.waitForJS(br.handle, "window.__frameReady === true", timeout: 15)
        let both = Set(await br.handle.rendererProcessIDs())
        ctx.log("renderers: \(both.sorted())")
        if both.count < 2 { try ctx.envBlocked("the frame shares the page's renderer (no site isolation)") }

        _ = try await ctx.js(br.handle, "(document.getElementById('other').contentWindow.postMessage({stickFor: 3000}, '*'), true)")
        await ctx.sleep(0.4)  // the frame's loop starts
        let frameStuck = Set(await br.handle.rendererProcessIDs())
        ctx.expectEqual(frameStuck.sorted(), both.sorted(), "the stuck frame's renderer is still listed")
        await ctx.sleep(3.5)  // the frame's 3 s loop ends

        _ = try await ctx.js(br.handle, "stickFor(3000)")
        await ctx.sleep(0.4)  // the page's loop starts
        let mainStuck = Set(await br.handle.rendererProcessIDs())
        ctx.expectEqual(mainStuck.sorted(), both.sorted(), "the stuck page's own renderer is still listed")
        await ctx.sleep(3.5)  // the page's 3 s loop ends
        let after = Set(await br.handle.rendererProcessIDs())
        ctx.expectEqual(after.sorted(), both.sorted(), "both answer again")
      }

      s.test("lifecycle: close(force:true) → browserDidClose", requires: web) { ctx in
        let br = try await ctx.openBrowser(try ctx.fixture("/nav/a.html"))
        br.handle.close(force: true)
        try await ctx.waitUntil("browserDidClose", timeout: 5) { br.probe.closed == 1 }
      }

      // MARK: Pages freed in place (Chromium patch 0009)
      EngineSuites.addDiscardTests(s, web: web.union([.foreground]))   // kept: never run in a background sweep (needs Chromium patch 0009)

    }]
  }

  /// The find checks of the `find:` test, on `br` (a Chromium or a WebKit page).
  @MainActor static func findChecks(_ ctx: E2EContext, _ br: E2EBrowser, _ engine: PageEngine) async throws {
    @MainActor func find(_ text: String, forward: Bool = true, matchCase: Bool = false, next: Bool = false) async throws -> FindResult {
      let n = br.probe.findResults.count
      br.handle.find(text, forward: forward, matchCase: matchCase, findNext: next)
      try await ctx.waitUntil("final find result for \(text)", timeout: 5) { br.probe.findResults.dropFirst(n).contains { $0.isFinal } }
      return br.probe.findResults.dropFirst(n).last { $0.isFinal }!
    }
    let r1 = try await find("needle")
    ctx.log("\(engine): find results so far: \(br.probe.findResults.map { "\($0.matchCount)/\($0.activeMatchOrdinal)\($0.isFinal ? "F" : "")" })")
    ctx.expectEqual(r1.matchCount, 7, "needle ×7 (case-insensitive, hidden excluded)")
    ctx.expectEqual(r1.activeMatchOrdinal, 1, "first match active")
    let r2 = try await find("needle", next: true)
    ctx.expectEqual(r2.activeMatchOrdinal, 2, "find next → ordinal 2")
    let r3 = try await find("needle", forward: false, next: true)
    ctx.expectEqual(r3.activeMatchOrdinal, 1, "find previous → ordinal 1")
    ctx.expectEqual(try await find("needle", matchCase: true).matchCount, 5, "case-sensitive needle ×5")
    ctx.expectEqual(try await find("zebra").matchCount, 1, "zebra ×1")
    ctx.expectEqual(try await find("dew-absent").matchCount, 0, "no matches")
    br.handle.stopFinding(clearSelection: true)

    // The count is the page's: the match it names is the one the page shows. A search activated nothing (CEF's
    // `findNext: false` is Chrome's `find_match`), so the count said 1 with no match current, every step showed the
    // match before the one counted, and the first step went to whichever frame the page had focused.
    br.handle.load(try ctx.fixture("/find/far.html"))
    try await ctx.waitForLoad(br, url: try ctx.fixture("/find/far.html"))
    for (step, (forward, next, ordinal)) in [(true, false, 1), (true, true, 2), (true, true, 3), (true, true, 1), (false, true, 3)].enumerated() {
      let r = try await find("beacon", forward: forward, next: next)
      ctx.expectEqual(r.matchCount, 3, "beacon ×3")
      ctx.expectEqual(r.activeMatchOrdinal, ordinal, "step \(step): the count")
      let shown = await ctx.poll(timeout: 3, interval: 0.1) {
        (try? await ctx.js(br.handle, "(r => r.top >= 0 && r.bottom <= innerHeight)(document.getElementById('m\(ordinal)').getBoundingClientRect())").bool) == true
      }
      let scrollY = (try? await ctx.js(br.handle, "scrollY").double) ?? -1
      ctx.expect(shown, "step \(step): the page shows match \(ordinal), the one counted", "scrollY \(scrollY)")
    }
    br.handle.stopFinding(clearSelection: true)

    br.handle.load(try ctx.fixture("/find/many.html"))
    try await ctx.waitForLoad(br, url: try ctx.fixture("/find/many.html"))
    let many = try await find("match")
    if engine == .chromium { ctx.expectEqual(many.matchCount, 1500, "1500 matches") }
    ctx.expectEqual(FindInPageCopy.matchLabel(for: many), "More than 1000 matches", "\(engine): more than 1000")
    br.handle.stopFinding(clearSelection: true)
  }

  /// The page's own process: a Chromium page's main renderer; a WebKit page's web content process (WebKit's private
  /// `_webProcessIdentifier`, which only tests read).
  @MainActor static func pageProcessID(_ handle: any BrowserHandle) -> Int32? {
    guard let webKit = handle as? WebKitBrowserHandle else { return handle.mainRendererProcessID }
    let selector = NSSelectorFromString("_webProcessIdentifier")
    guard webKit.webView.responds(to: selector), let imp = webKit.webView.method(for: selector) else { return nil }
    let pid = unsafeBitCast(imp, to: (@convention(c) (AnyObject, Selector) -> Int32).self)(webKit.webView, selector)
    return pid > 0 ? pid : nil
  }
}

extension E2EContext {
  /// Adopts a page-created child browser: own probe (window.close → close), hosted in its own window (not key).
  func adoptChild(_ child: E2EBrowserProbe.Child, name: String, floating: Bool = false) -> E2EBrowser {
    let probe = E2EBrowserProbe(name: name)
    child.handle.delegate = probe
    let w = CGFloat(child.features.width ?? 520), h = CGFloat(child.features.height ?? 560)
    let host = E2EBrowserWindow(title: name, size: NSSize(width: max(240, w), height: max(200, h)))
    env.registerOwnWindow(host.window)
    if floating { host.window.level = .floating }
    if let parent = guardWindow { host.window.setFrameOrigin(NSPoint(x: parent.frame.maxX - host.window.frame.width + 40, y: parent.frame.minY + 40)) }
    host.host(child.handle)
    host.window.orderFront(nil)
    child.handle.setVisible(true)
    let b = E2EBrowser(handle: child.handle, probe: probe, host: host)
    probe.onCloseRequest = { [weak probe] in if probe?.closed == 0 { child.handle.close(force: true) } }
    probe.onClose = { host.window.orderOut(nil) }
    runner.retain(b)
    onCleanup { [weak runner] in
      if b.probe.closed == 0 { b.handle.close(force: true) }
      host.close()
      runner?.release(b)
    }
    return b
  }

  /// The probe extension (loaded by the harness with --load-extension, or loaded here).
  /// Chromium patch 0018's exports are in the engine (device choosers and file access questions); ENV otherwise.
  func requireSiteQuestionsPatch() throws {
    if DewEngineBootstrap.diagnostics(engine)["siteQuestions"] as? Bool != true {
      try envBlocked("this engine has no Chromium patch 0018 (device choosers and file access questions)")
    }
  }

  func probeExtension() async throws -> ExtensionInfo {
    await engine.extensions.refresh()
    if let e = engine.extensions.installed.first(where: { $0.name == "Dew E2E Probe" }) { return e }
    // From the checkout the app runs from: an app built on another Mac and copied here has no build tree beside it.
    let id = try await engine.extensions.loadUnpacked(at: try checkoutFile("Tests/Fixtures/extension/probe"))
    await engine.extensions.refresh()
    return try unwrap(engine.extensions.installed.first { $0.id == id }, "probe extension loaded (\(id))")
  }

  /// The engine's framework lists this Chromium patch (`DewChromiumPatches`, by name); ENV otherwise.
  func requireChromiumPatch(_ name: String, _ label: String) throws {
    if !hasChromiumPatch(name) { try envBlocked("this engine has no Chromium patch \(label)") }
  }

  /// The engine's framework lists this Chromium patch (by name), as `requireChromiumPatch` reads it.
  func hasChromiumPatch(_ name: String) -> Bool {
    let patches = DewEngineBootstrap.diagnostics(engine)["chromiumPatches"] as? [String] ?? []
    return patches.contains { $0.contains(name) }
  }

  /// Chromium patch 0017's exports are in the engine (extension actions without Chrome's toolbar); ENV otherwise.
  func requireExtensionActionPatch() throws {
    if DewEngineBootstrap.diagnostics(engine)["extensionActions"] as? Bool != true {
      try envBlocked("this engine has no Chromium patch 0017 (extension actions without Chrome's toolbar)")
    }
  }

  /// Sends the probe's content script on extension/page.html a request (`what`, plus `extra` fields) and returns what it
  /// publishes back under that name.
  func askProbe(_ br: E2EBrowser, _ what: String, _ extra: [String: String] = [:]) async throws -> JSONValue {
    let fields = extra.map { ", \(jsString($0.key)): \(jsString($0.value))" }.joined()
    _ = try await js(br.handle, """
      (window.__probeAnswer = null, window.addEventListener('message', function h(e) {
        if (!e.data || e.data.source !== 'dewprobe' || e.data.name !== \(jsString(what))) return;
        window.__probeAnswer = e.data.value || {}; window.removeEventListener('message', h);
      }), window.postMessage({type: 'dewprobe-request', what: \(jsString(what))\(fields)}, '*'), true)
      """)
    return try await waitForJS(br.handle, "window.__probeAnswer", timeout: 25)
  }

  /// A file of the checkout the app runs from (E2ECheckout: the one run-e2e.sh runs in, else the one whose build folder
  /// holds the app, else one beside the app).
  func checkoutFile(_ path: String) throws -> URL {
    let candidates = E2ECheckout.candidates()
    let found = E2ECheckout.file(path, candidates: candidates)
    try require(found != nil, "\(path) in the checkout", found == nil ? E2ECheckout.missing(path, candidates: candidates) : nil)
    return found!
  }

  /// The microphone fixture (`Tests/Fixtures/extension/mic`), loaded unpacked once per launch.
  func micExtension() async throws -> ExtensionInfo {
    await engine.extensions.refresh()
    if let e = engine.extensions.installed.first(where: { $0.name == "Dew E2E Microphone" }) { return e }
    let id = try await engine.extensions.loadUnpacked(at: try checkoutFile("Tests/Fixtures/extension/mic"))
    await engine.extensions.refresh()
    return try unwrap(engine.extensions.installed.first { $0.id == id }, "microphone extension loaded (\(id))")
  }

  /// The microphone fixture's offscreen recorder lets go of a live track it holds (`__hold`), from a page of its own.
  func releaseOffscreenMicrophone(_ origin: URL) async {
    guard let page = try? await openBrowser(origin.appendingPathComponent("page.html")) else { return }
    try? await waitForJS(page.handle, "window.__result && window.__result.ready === true", timeout: 10)
    _ = try? await js(page.handle, "window.__release()")
    page.handle.close(force: true)
  }

  /// The side panel fixture (`Tests/Fixtures/extension/sidepanel`), loaded unpacked once per launch.
  func sidePanelExtension() async throws -> ExtensionInfo {
    await engine.extensions.refresh()
    if let e = engine.extensions.installed.first(where: { $0.name == "Dew E2E Side Panel" }) { return e }
    let id = try await engine.extensions.loadUnpacked(at: try checkoutFile("Tests/Fixtures/extension/sidepanel"))
    await engine.extensions.refresh()
    return try unwrap(engine.extensions.installed.first { $0.id == id }, "side panel extension loaded (\(id))")
  }

  /// Asks the probe extension (via its content script on extension/page.html) to talk to a native messaging host:
  /// `{id, port: {acked, origin, parentPid} | {error}, oneShot: {echo, …} | {error}}`.
  func askNativeHost(_ br: E2EBrowser, _ host: String) async throws -> JSONValue {
    _ = try await js(br.handle, """
      (window.__native = null, window.addEventListener('message', function h(e) {
        if (!e.data || e.data.source !== 'dewprobe' || e.data.name !== 'native') return;
        window.__native = e.data.value; window.removeEventListener('message', h);
      }), window.postMessage({type: 'dewprobe-request', what: 'native', host: '\(host)'}, '*'), true)
      """)
    return try await waitForJS(br.handle, "window.__native", timeout: 25)
  }

  /// Native messaging host for the probe: echoes pings, acknowledges acks, and says who launched it.
  static let echoNativeHost = """
    #!/usr/bin/python3
    import json, os, struct, sys
    info = {'origin': sys.argv[1] if len(sys.argv) > 1 else None, 'parentPid': os.getppid()}
    def send(message):
        data = json.dumps(message).encode()
        sys.stdout.buffer.write(struct.pack('<I', len(data)) + data)
        sys.stdout.buffer.flush()
    while True:
        header = sys.stdin.buffer.read(4)
        if len(header) < 4:
            break
        message = json.loads(sys.stdin.buffer.read(struct.unpack('<I', header)[0]))
        if 'ping' in message:
            send(dict(info, echo=message['ping']))
        elif 'ack' in message:
            send(dict(info, acked=message['ack']))

    """
}

extension E2EContext {
  /// Real camera/mic capture needs macOS privacy consent even with fake devices; the engine refuses immediately in
  /// automation when it is not authorized (DewEngineBootstrap.systemMediaPermissions / lastSystemMediaDenial) → ENV.
  func requireSystemMedia(_ kinds: [String]) throws {
    guard !runner.engineIsMock else { return }
    let perms = DewEngineBootstrap.systemMediaPermissions()
    let missing = kinds.filter { perms[$0] != "authorized" }
    if !missing.isEmpty {
      try envBlocked("macOS privacy consent for \(missing.map { "\($0)=\(perms[$0] ?? "?")" }.joined(separator: ", ")) is not granted to this build (automation cannot answer TCC)\(DewEngineBootstrap.lastSystemMediaDenial.map { "; engine: \($0)" } ?? "")")
    }
  }
}
