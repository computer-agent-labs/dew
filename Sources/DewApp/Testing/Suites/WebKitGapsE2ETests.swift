#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine
import WebKit

/// What a WebKit page does as a Chromium page does, beyond loading and asking: printing and its source, Find's count,
/// mute and the media keys, the camera, microphone and screen signs, the picture behind a crashed page, Task Manager,
/// hover under the floating sidebar, the page's own icon, Fit page width, Back after an engine switch, the spare page
/// and developer mode. `scripts/run-e2e.sh webkit-gaps` (explicit only). The fixture server's primary origin is on the
/// WebKit list for each test (`WebKitRoutingE2ESuites.setUp`), so its pages open in WebKit.
final class WebKitGapsE2ESuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("webkit-gaps", explicitOnly: true) { s in
      s.summary = "A WebKit page as a Chromium page: print, source, find count, mute, media keys, in-use signs, crash picture, Task Manager, hover, icon, fit width, Back after a switch, spare, developer mode"
      let web: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]

      // The private WebKit calls Dew makes, each guarded at its use: which this macOS's WebKit has (run on each macOS
      // Dew supports). Each missing one names the fallback Dew takes.
      s.test("private WebKit calls: which this macOS has", timeout: 30, requires: [.realEngine]) { ctx in
        let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let calls: [(String, Bool)] = WebKitPrivateCalls.viewSelectors.map { ($0, view.responds(to: NSSelectorFromString($0))) }
        let version = ProcessInfo.processInfo.operatingSystemVersionString
        for (name, there) in calls { ctx.log("\(version): \(name) \(there ? "there" : "MISSING")") }
        ctx.expect(calls.allSatisfy(\.1), "every private call Dew uses is there on \(version)",
                   calls.filter { !$0.1 }.map(\.0).joined(separator: ", "))
      }

      // ⌘P: macOS's print panel as a sheet on the page's window; its Cancel closes it and the page answers again. The
      // page's own Print button (`window.print()`) opens it too, and as in Chromium and Safari the page's call returns
      // once it's gone: `beforeprint`, the sheet, then the code after `print()`. WebKit queues `afterprint` as a task, so
      // it comes just after that code (in Chromium, before `print()` returns).
      s.test("print: ⌘P and the page's window.print() open the print sheet on a WebKit page; Cancel closes it", timeout: 90,
             requires: web) { ctx in
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let (tab, b) = try await Self.page(ctx, app, d, w, "/dew/print-preview.html")
        let window = try ctx.unwrap(b.view.window, "the page's window")
        // A sheet left up holds the window for every test after.
        ctx.onCleanup { if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .cancel) } }
        /// The panel's own Cancel, as a click (a key reaches no sheet of a window that isn't in front).
        @MainActor func cancel(_ sheet: NSWindow) throws {
          func buttons(_ v: NSView?) -> [NSButton] { guard let v else { return [] }; return (v as? NSButton).map { [$0] } ?? v.subviews.flatMap(buttons) }
          try ctx.unwrap(buttons(sheet.contentView).first { $0.title == "Cancel" }, "the panel's Cancel").performClick(nil)
        }
        @MainActor func sheet(_ how: String, shot: Bool = false, open: () async throws -> Void) async throws -> NSWindow {
          try await open()
          try await ctx.waitUntil("\(how): the print sheet is up", timeout: 10) { window.attachedSheet != nil }
          let sheet = try ctx.unwrap(window.attachedSheet, "the sheet")
          await ctx.sleep(1)
          if shot {
            ctx.capture(window, "webkit-print-sheet-\(how)")
            // The sheet itself shows only on screen (a window capture leaves it out): a run with screen captures only.
            if let screen = window.screen { ctx.captureScreen(screen, "webkit-print-sheet-\(how)-screen") }
          }
          return sheet
        }
        let fromDew = try await sheet("cmd-p", shot: true) { app.printPage(tab.id) }
        ctx.expect(fromDew is NSPanel, "a print panel", "\(type(of: fromDew))")
        try cancel(fromDew)
        try await ctx.waitUntil("⌘P: Cancel closed it", timeout: 10) { window.attachedSheet == nil }
        ctx.expectEqual(try await WebKitRoutingE2ESuites.js(b, "window.__ready === true") as? Bool, true, "the page answers")

        // The page waits in print() while the sheet is up, and answers no script: nothing asks it until the sheet's gone.
        // Its print() comes a moment after this script's answer (WebKit answers it after a timer of 0 has run).
        _ = try await WebKitRoutingE2ESuites.js(b, """
          (() => { const order = window.__printOrder = [];
            // From the page's own print() on: ⌘P's afterprint can still be on its way (it is, on screen).
            const note = e => order.length && order.push(e.type);
            addEventListener('beforeprint', note); addEventListener('afterprint', note);
            setTimeout(() => { order.push('print()'); print(); order.push('returned') }, 500); return true; })()
          """)
        ctx.log("print: asked")
        let fromPage = try await sheet("window-print") {}
        ctx.log("print: the sheet is up")
        try cancel(fromPage)
        try await ctx.waitUntil("window.print(): Cancel closed it", timeout: 10) { window.attachedSheet == nil }
        ctx.log("print: the sheet is gone")
        try await ctx.waitUntil("the page's print() returned, and afterprint came", timeout: 10) {
          (try? await WebKitRoutingE2ESuites.js(b, "window.__printOrder.includes('afterprint')")) as? Bool == true
        }
        ctx.expectEqual(try await WebKitRoutingE2ESuites.js(b, "window.__printOrder.join(' ')") as? String,
                        "print() beforeprint returned afterprint", "the page's print() returned once the sheet was gone")

        // A page that prints in a loop gets one sheet; the calls right after it return at once (Chromium's throttle),
        // so the window isn't held under print sheets. Past the 2 s since its last print first.
        await ctx.sleep(2.2)
        _ = try await WebKitRoutingE2ESuites.js(b, """
          (() => { window.__loopReturned = 0;
            setTimeout(() => { for (let i = 0; i < 3; i++) { print(); window.__loopReturned++ } }, 500); return true; })()
          """)
        let looped = try await sheet("loop") {}
        try cancel(looped)
        try await ctx.waitUntil("the loop's sheet closed", timeout: 10) { window.attachedSheet == nil }
        try await ctx.waitUntil("the loop's print() calls all returned", timeout: 5) {
          (try? await WebKitRoutingE2ESuites.js(b, "window.__loopReturned")) as? Int == 3
        }
        await ctx.sleep(1)
        ctx.expect(window.attachedSheet == nil, "no second sheet from the loop")
      }

      // A hidden page's own print() is held until the page shows, as a Chromium page's: the call returns at once, no sheet
      // comes over the page in front, and the sheet comes when the page shows.
      s.test("print: a hidden WebKit page's print() returns at once, and its sheet comes when the page shows", timeout: 90,
             requires: web) { ctx in
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let f = try ctx.unwrap(ctx.fixtures, "fixtures")
        let tree = try await ctx.workspace(d, "Print hold", tree: [("held", []), ("front", [])],
                                           urls: [f.url("/dew/print-preview.html", [:]), f.url("/nav/a.html", [:])])
        let (held, front) = (tree["held"], tree["front"])
        try await ctx.clickRow(d, w, held)
        let b = try await ctx.readyBrowser(d, w, held, fixtureReady: false, timeout: 30)
        try ctx.require(b.pageEngine == .webkit, "a WebKit page")
        let window = try ctx.unwrap(b.view.window, "the page's window")
        ctx.onCleanup { if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .cancel) } }
        try await ctx.clickRow(d, w, front)
        _ = try await ctx.readyBrowser(d, w, front, fixtureReady: false, timeout: 30)
        try await ctx.waitUntil("the first page hidden", timeout: 10) { b.view.window == nil || b.view.isHiddenOrHasHiddenAncestor }
        _ = try await WebKitRoutingE2ESuites.js(b, "(window.__returned = false, setTimeout(() => { print(); window.__returned = true }, 0), true)")
        try await ctx.waitUntil("its print() returned", timeout: 5) {
          (try? await WebKitRoutingE2ESuites.js(b, "window.__returned")) as? Bool == true
        }
        await ctx.sleep(0.5)
        ctx.expect(window.attachedSheet == nil, "no print sheet over the page in front")
        try await ctx.clickRow(d, w, held)
        try await ctx.waitUntil("shown, its print sheet is up", timeout: 10) { window.attachedSheet != nil }
        if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .cancel) }
        try await ctx.waitUntil("the sheet closed", timeout: 10) { window.attachedSheet == nil }

        // A held print from a frame that's gone by the time the page shows: nothing, never the whole page instead.
        try await ctx.clickRow(d, w, front)
        try await ctx.waitUntil("hidden again", timeout: 10) { b.view.window == nil || b.view.isHiddenOrHasHiddenAncestor }
        _ = try await WebKitRoutingE2ESuites.js(b, """
          (() => { window.__framePrinted = false; const f = document.createElement('iframe'); f.id = 'printer';
            f.srcdoc = '<p>frame</p>'; f.onload = () => { f.contentWindow.print(); window.__framePrinted = true; };
            document.body.append(f); return true; })()
          """)
        try await ctx.waitUntil("the frame's print() returned", timeout: 5) {
          (try? await WebKitRoutingE2ESuites.js(b, "window.__framePrinted")) as? Bool == true
        }
        _ = try await WebKitRoutingE2ESuites.js(b, "(document.getElementById('printer').remove(), true)")
        await ctx.sleep(2.2)  // past the throttle's 2 s since the last print, so only the frame's going stops it
        try await ctx.clickRow(d, w, held)
        try await ctx.waitUntil("shown again", timeout: 10) { b.view.window === window && !b.view.isHiddenOrHasHiddenAncestor }
        await ctx.sleep(1.5)
        ctx.expect(window.attachedSheet == nil, "the gone frame's print: no sheet")
      }

      // A page an agent drives out of sight (lent to a window nobody sees) gets no print sheet: its print() returns at once
      // (a sheet there would show from nowhere, or sit unseen with print() waiting on it).
      // In front: a background run keeps Dew on a desktop of its own, where a drive never lends the page.
      s.test("print: a WebKit page an agent drives hidden gets no print sheet, and its print() returns", timeout: 90,
             requires: web.union([.foreground])) { ctx in
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let (_, b) = try await Self.page(ctx, app, d, w, "/dew/print-preview.html")
        let page = try ctx.unwrap(b as? WebKitBrowserHandle, "a WebKit page")
        // Another workspace's page in front: this one is hidden.
        _ = try await Self.page(ctx, app, d, w, "/nav/a.html")
        try await ctx.waitUntil("the first page hidden", timeout: 10) { page.view.window == nil || page.view.isHiddenOrHasHiddenAncestor }
        ctx.onCleanup { page.endDrive(because: "the test ended") }
        let held = await page.drive()
        guard let host = page.agentHost else { try ctx.skip("the drive didn't lend the page (\(held.map { "\($0)" } ?? "it runs in place"))"); return }
        ctx.onCleanup { if let sheet = host.attachedSheet { host.endSheet(sheet, returnCode: .cancel) } }
        _ = try await WebKitRoutingE2ESuites.js(b, "(window.__returned = false, setTimeout(() => { print(); window.__returned = true }, 0), true)")
        try await ctx.waitUntil("its print() returned", timeout: 5) {
          (try? await WebKitRoutingE2ESuites.js(b, "window.__returned")) as? Bool == true
        }
        ctx.expect(host.attachedSheet == nil && page.webView.window?.attachedSheet == nil, "no print sheet on the window it's lent to")
      }

      // View page source: `view-source:` and the page's address in a new page in front, in Chromium.
      s.test("view source: a WebKit page's source opens in a new Chromium page in front", timeout: 90, requires: web) { ctx in
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let (tab, b) = try await Self.page(ctx, app, d, w, "/nav/a.html")
        let address = try ctx.unwrap(b.state.url, "the page's address")
        let before = Set(tab.workspace?.tabs.map(\.id) ?? [])
        b.viewSource()
        try await ctx.waitUntil("a new page opened", timeout: 10) {
          (tab.workspace?.tabs.map(\.id) ?? []).contains { !before.contains($0) }
        }
        let opened = try ctx.unwrap(tab.workspace?.tabs.first { !before.contains($0.id) }, "the new page")
        let source = try ctx.unwrap(URL(string: "view-source:" + address.absoluteString), "source address")
        try await ctx.waitUntil("it's the page's source, in front", timeout: 15) {
          app.library.currentWorkspace?.activeTab === opened && app.runtime.browser(for: opened)?.state.url == source
        }
        ctx.expectEqual(app.runtime.browser(for: opened)?.pageEngine, .chromium, "in Chromium")
        try await ctx.waitUntil("its source drew", timeout: 15) { app.runtime.browser(for: opened)?.state.isLoading == false }
        await ctx.sleep(1)
        ctx.capture(w, "webkit-view-source")
      }

      // The page's own right-click menu (WebKit's, with Dew's items) has View page source; picking it opens the source.
      s.test("view source: a WebKit page's right-click menu has View page source", timeout: 90,
             requires: web.union([.foreground])) { ctx in
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let (tab, b) = try await Self.page(ctx, app, d, w, "/nav/a.html")
        await ctx.sleep(0.5)
        let shot = await WebKitRoutingE2ESuites.captureContextMenu(ctx, w, "webkit-menu-view-source") {
          await E2EInput.click(at: WebKitRoutingE2ESuites.emptyPoint(in: app.runtime.shownView(for: tab) ?? b.view), in: w, button: .right)
        }
        ctx.log("the WebKit page's menu: \(shot.titles)")
        ctx.expect(shot.titles.contains("View page source"), "View page source in the page's menu", "\(shot.titles)")
      }

      // The find bar on a WebKit page with 12 matches: its count, then two steps on (a picture of each; before this
      // change it said "1 of 1" for any hit).
      s.test("shots: find bar on a WebKit page with 12 matches", timeout: 90, requires: web) { ctx in
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let (tab, b) = try await Self.page(ctx, app, d, w, "/find/many.html", query: ["n": "12"])
        // The matches below the bar, large enough to see their highlights in the picture.
        _ = try await Self.pageWorld(b, "(() => { document.body.style.cssText = 'padding: 120px 40px; font: 28px/1.6 system-ui'; return true; })()")
        let live = tab.liveState
        ctx.onCleanup { live.isFinding = false; live.findQuery = "" }
        live.findQuery = "match"
        live.isFinding = true
        try await ctx.waitUntil("the bar searched", timeout: 5) { live.findResult?.isFinal == true }
        await ctx.sleep(0.5)
        ctx.log("first: \(FindInPageCopy.matchLabel(for: live.findResult) ?? "-")")
        ctx.capture(w, "webkit-find-first")
        for _ in 0..<2 {
          let before = live.findResult
          b.find("match", forward: true, matchCase: false, findNext: true)
          _ = await ctx.poll(timeout: 3) { live.findResult != before }
        }
        await ctx.sleep(0.5)
        let label = FindInPageCopy.matchLabel(for: live.findResult) ?? "-"
        ctx.log("after two steps: \(label)")
        ctx.capture(w, "webkit-find-third")
        // The highlights are drawn by WebKit on screen only: a run with screen captures only.
        if let screen = w.screen { ctx.captureScreen(screen, "webkit-find-third-screen") }
        ctx.expectEqual(label, "3 of 12 matches", "the count and the place")
      }

      // Mute is the whole page's, as on a Chromium page: sound it starts after the mute (a new element, a frame's) stays
      // silent, and so does the next document's; unmuted, it's heard again. Heard = as Safari's tab speaker shows it.
      s.test("mute: a muted WebKit page stays silent for sound it starts later, in its frames, and on its next document",
             timeout: 90, requires: web) { ctx in
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let (tab, b) = try await Self.page(ctx, app, d, w, "/media/session.html")
        let page = try ctx.unwrap(b as? WebKitBrowserHandle, "the WebKit page")
        // Playing audio, and the page's audio not muted: WebKit's "playing audio" stays on under the page's own mute (the
        // tab's speaker shows crossed out then). Script's mute (the fallback) mutes the elements, which ends "playing audio".
        @MainActor func pageMuted() -> Bool { ((page.webView.value(forKey: "_mediaMutedState") as? UInt) ?? 0) & 1 != 0 }
        @MainActor func heard() -> Bool { ((page.webView.value(forKey: "_isPlayingAudio") as? Bool) ?? false) && !pageMuted() }
        @MainActor func silentWhilePlaying(_ what: String, _ playing: String) async throws {
          try await ctx.waitUntil("\(what): it plays", timeout: 10) { (try? await Self.pageWorld(b, playing)) as? Bool == true }
          let heardAtAll = await ctx.poll(timeout: 2) { heard() }
          ctx.expect(!heardAtAll, "\(what): muted, it isn't heard")
        }
        _ = try await Self.pageWorld(b, "document.getElementById('play').click(), true")
        try await ctx.waitUntil("unmuted, the page's tone is heard", timeout: 10) { heard() }
        _ = try await Self.pageWorld(b, "document.getElementById('pause').click(), true")
        try await ctx.waitUntil("paused, nothing is heard", timeout: 5) { !heard() }

        b.setAudioMuted(true)
        ctx.expect(tab.liveState.isMuted, "the page says it's muted")
        _ = try await Self.pageWorld(b, """
          (() => { const f = document.createElement('iframe'); f.id = 'late-frame';
            f.srcdoc = '<audio loop src="/media/tone-long.webm"></audio>'; document.body.appendChild(f); return true; })()
          """)
        try await ctx.waitUntil("the frame loaded", timeout: 10) {
          (try? await Self.pageWorld(b, "!!document.getElementById('late-frame').contentDocument.querySelector('audio')")) as? Bool == true
        }
        _ = try await Self.pageWorld(b, """
          (() => { const a = new Audio('/media/tone-long.webm'); a.loop = true; a.volume = 0.1; window.__late = a; a.play().catch(() => {});
            const x = document.getElementById('late-frame').contentDocument.querySelector('audio'); x.volume = 0.1; x.play().catch(() => {});
            return true; })()
          """)
        try await silentWhilePlaying("a new element and a frame's",
                                     "!!window.__late && !window.__late.paused && !document.getElementById('late-frame').contentDocument.querySelector('audio').paused")
        _ = ctx.capture(w, "webkit-muted-page")
        b.setAudioMuted(false)
        try await ctx.waitUntil("unmuted, they're heard", timeout: 5) { heard() }

        b.setAudioMuted(true)
        b.load(try ctx.fixture("/media/session.html", ["n": "2"]))
        try await ctx.waitUntil("the next document loaded", timeout: 15) {
          let there = (try? await Self.pageWorld(b, "location.search.includes('n=2') && !!document.getElementById('play')")) as? Bool == true
          return there && !b.state.isLoading
        }
        _ = try await Self.pageWorld(b, "document.getElementById('play').click(), true")
        try await silentWhilePlaying("the next document", "!document.getElementById('a').paused")
        ctx.expect(tab.liveState.isMuted, "still muted")
        b.setAudioMuted(false)
        try await ctx.waitUntil("unmuted, it's heard", timeout: 5) { heard() }
      }

      // The player card's next and previous on a WebKit page call the page's own media session handlers, and its play
      // and pause call the page's own when it took them, as on a Chromium page (a picture of the card with them).
      s.test("media session: the player card's next, previous, play and pause call a WebKit page's own handlers", timeout: 90,
             requires: web) { ctx in
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let tree = try await ctx.workspace(d, "WebKit session", tree: [("player", []), ("other", [])],
                                           urls: [try ctx.fixture("/media/session.html", ["own": "1"]), try ctx.fixture("/tab", ["n": "other"])])
        try await ctx.clickRow(d, w, tree["player"])
        let b = try await ctx.readyBrowser(d, w, tree["player"], fixtureReady: false, timeout: 30)
        try ctx.require(b.pageEngine == .webkit, "listed: WebKit")
        let tab = try ctx.unwrap(UUID(uuidString: tree["player"]).flatMap { app.library.tab(withID: $0) }, "the player's tab")
        @MainActor func calls() async -> [String: Int] {
          ((try? await Self.pageWorld(b, "window.__result.calls")) as? [String: Any])?.compactMapValues { $0 as? Int } ?? [:]
        }
        _ = try await Self.pageWorld(b, "document.getElementById('play').click(), true")
        try await ctx.waitUntil("the page plays, with a media session", timeout: 10) { tab.liveState.mediaSession?.isPlaying == true }
        try await ctx.waitUntil("the page's next and previous reach the session", timeout: 5) {
          tab.liveState.mediaSession?.canGoNext == true && tab.liveState.mediaSession?.canGoPrevious == true
        }
        await d.e2eSelectTab(id: tree["other"])
        try await ctx.waitUntil("the card shows for the WebKit page", timeout: 6) { app.nowPlaying.card?.id == tab.id }
        await ctx.sleep(0.5)
        _ = ctx.capture(w, "webkit-player-card-next")

        b.mediaControl(.next)
        try await ctx.waitUntil("next: the page's handler", timeout: 5) { await calls()["next"] == 1 }
        ctx.expectEqual(try await Self.pageWorld(b, "window.__result.track") as? Int, 2, "the page went to its next track")
        try await ctx.waitUntil("the card's title follows", timeout: 5) { tab.liveState.mediaSession?.title.hasPrefix("Track 2") == true }
        b.mediaControl(.previous)
        try await ctx.waitUntil("previous: the page's handler", timeout: 5) { await calls()["previous"] == 1 }
        ctx.expectEqual(try await Self.pageWorld(b, "window.__result.track") as? Int, 1, "back to its first track")
        app.nowPlaying.togglePlay()
        try await ctx.waitUntil("pause: the page's own handler, which pauses", timeout: 5) {
          await calls()["pause"] == 1 && tab.liveState.mediaSession?.isPlaying == false
        }
        app.nowPlaying.togglePlay()
        try await ctx.waitUntil("play: the page's own handler, which plays", timeout: 5) {
          await calls()["play"] == 1 && tab.liveState.mediaSession?.isPlaying == true
        }
        _ = try await Self.pageWorld(b, "document.getElementById('end').click(), true")
        try await ctx.waitUntil("its handlers gone with its media, the session ends", timeout: 8) { tab.liveState.mediaSession == nil }
      }

      // The camera, microphone and screen in use light a WebKit page's signs, as a Chromium page's: on while the page
      // holds them, off once it stops; Stop sharing ends the screen share alone (WebKit's mock devices).
      s.test("in use: a WebKit page's camera, microphone and screen light its signs and clear when they stop; Stop sharing ends the screen alone",
             timeout: 90, requires: web) { ctx in
        WebKitBrowserEngine.usesMockCaptureDevices = true
        ctx.onCleanup { WebKitBrowserEngine.usesMockCaptureDevices = false }
        try ctx.forgetMediaPermission()
        ctx.onCleanup { try? ctx.forgetMediaPermission() }
        let br = try await WebKitPromptsE2ESuites.webKitPage(ctx, "/nav/a.html")
        guard try await ctx.js(br.handle, "!!(navigator.mediaDevices && navigator.mediaDevices.getDisplayMedia)").bool == true else {
          try ctx.envBlocked("this Mac's WebKit has no getDisplayMedia")
        }
        br.probe.mediaDecision = { $0 }
        ctx.expect(!br.state.isCapturingCamera && !br.state.isCapturingMicrophone && !br.state.isCapturingScreen, "nothing in use at first")
        ctx.expectEqual(try await ctx.js(br.handle, "navigator.mediaDevices.getUserMedia({video: true, audio: true}).then(s => { window.__cam = s; return 'live' }, e => e.name)").string,
                        "live", "the camera and microphone allowed")
        try await ctx.waitUntil("the camera and microphone signs", timeout: 10) { br.state.isCapturingCamera && br.state.isCapturingMicrophone }
        ctx.expectEqual(try await ctx.js(br.handle, "navigator.mediaDevices.getDisplayMedia({video: true}).then(s => { window.__screen = s; return 'live' }, e => e.name)").string,
                        "live", "the screen allowed")
        try await ctx.waitUntil("the screen sign, with a share its row can stop", timeout: 10) {
          br.state.isCapturingScreen && br.state.screenShare?.kind == .screen
        }
        br.handle.stopScreenShare()
        try await ctx.waitUntil("Stop sharing ends the screen share", timeout: 10) { !br.state.isCapturingScreen && br.state.screenShare == nil }
        ctx.expectEqual(try await ctx.js(br.handle, "window.__screen.getVideoTracks()[0].readyState").string, "ended", "the page's screen track ended")
        ctx.expect(br.state.isCapturingCamera && br.state.isCapturingMicrophone, "the camera and microphone go on")
        _ = try await ctx.js(br.handle, "window.__cam.getTracks().forEach(t => t.stop()), true")
        try await ctx.waitUntil("stopped by the page, their signs clear", timeout: 10) { !br.state.isCapturingCamera && !br.state.isCapturingMicrophone }
      }

      // A WebKit page sharing its screen: its row has the share's Stop, as a Chromium page's (a picture of it), and Stop
      // ends the page's track.
      s.test("shots: a WebKit page sharing the screen has Stop on its row; Stop ends it", timeout: 120, requires: web) { ctx in
        WebKitBrowserEngine.usesMockCaptureDevices = true
        ctx.onCleanup { WebKitBrowserEngine.usesMockCaptureDevices = false }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let (tab, b) = try await Self.page(ctx, app, d, w, "/nav/a.html")
        ctx.onCleanup { b.stopScreenShare(); app.cards.dismissAllInWindow() }
        _ = try await ctx.js(b, """
          navigator.mediaDevices.getDisplayMedia({video: true}).then(s => { window.__share = s; document.title = 'Shared'; },
            e => { document.title = 'Refused ' + e.name; }), true
          """, userGesture: true)
        let screen = try await ctx.visibleControl("modal.screenShare.screen", in: w, "Dew's picker: Entire screen", timeout: 10)
        // A site's question takes no click for a double-click interval after it comes up (the answer guard).
        await ctx.sleep(NSEvent.doubleClickInterval + 0.2)
        await E2EInput.click(at: NSPoint(x: screen.midX, y: screen.midY), in: w)
        await ctx.sleep(0.3)
        let share = try await ctx.visibleControl("modal.screenShare.share", in: w, "Share")
        await E2EInput.click(at: NSPoint(x: share.midX, y: share.midY), in: w)
        try await ctx.waitUntil("the page shares the screen", timeout: 15) { b.state.title == "Shared" }
        let stopID = "tabRow.screenShare.stop.\(tab.id.uuidString)"
        let stop = try await ctx.visibleControl(stopID, in: w, "the row's Stop", timeout: 5)
        await ctx.sleep(0.3)
        ctx.capture(w, "webkit-screen-share-row")
        await E2EInput.click(at: NSPoint(x: stop.midX, y: stop.midY), in: w)
        try await ctx.waitUntil("the share ends", timeout: 10) { b.state.screenShare == nil }
        ctx.expectEqual(try await ctx.js(b, "window.__share.getVideoTracks()[0].readyState").string, "ended", "the page's track")
        ctx.expect(E2EViewFrames.frame(stopID, in: w) == nil, "the mark goes")
      }

      // A WebKit page whose process crashed shows its last picture behind the crash card's frost, as a Chromium page
      // does (light and dark pictures); before, the frost was over nothing.
      s.test("crash picture: a crashed WebKit page shows its last picture behind the frost", timeout: 90, requires: web) { ctx in
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let (tab, b) = try await Self.page(ctx, app, d, w, "/nav/a.html")
        try await ctx.waitUntil("a picture of the page", timeout: 10) { b.lastPicture?.url?.path == "/nav/a.html" }
        if let picture = b.lastPicture?.image { ctx.log("picture \(picture.width)×\(picture.height) px") }
        ctx.expect((b.lastPicture?.image.width ?? 0) <= Int(WebKitBrowserHandle.pictureWidth), "a small one")
        // A person's scroll on the page takes a new one (once the last is 15 s old); a page left alone takes none.
        let first = try ctx.unwrap(b.lastPicture?.image, "the first picture")
        _ = try await ctx.js(b, "(document.body.style.background = 'rgb(0, 128, 0)', true)")
        let page = try ctx.unwrap(b as? WebKitBrowserHandle, "a WebKit page")
        let wheel = try ctx.unwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -10, wheel2: 0, wheel3: 0)
          .flatMap { NSEvent(cgEvent: $0) }, "a scroll event")
        page.webView.scrollWheel(with: wheel)
        try await ctx.waitUntil("a new picture after the scroll", timeout: 20) { b.lastPicture.map { $0.image !== first } == true }
        let pid = try ctx.unwrap(EngineSuites.pageProcessID(b), "the page's web content process")
        kill(pid, SIGKILL)
        try await ctx.waitUntil("the crash card shows", timeout: 10) { tab.liveState.trouble == .crashed(again: false) }
        ctx.expect(tab.liveState.troublePicture != nil, "with the page's last picture behind the frost")
        let previous = app.preferences.colorScheme
        for (scheme, label) in [(ColorSchemeSetting.light, "light"), (.dark, "dark")] {
          app.colorScheme = scheme
          await ctx.sleep(0.8)
          ctx.capture(w, "webkit-crashed-\(label)")
        }
        app.colorScheme = previous
      }

      // A WebKit page freed in place comes back under its picture, which goes once the page has drawn again, as a Chromium
      // page's comeback (its load held, so the picture shows meanwhile).
      s.test("comeback: a WebKit page freed in place comes back under its picture", timeout: 120, requires: web) { ctx in
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let comebacks = app.runtime.comebacks
        let page = try ctx.fixture("/comeback/page.html")
        let ids = try await ctx.workspace(d, "WebKit comeback", tree: [("t", []), ("o", [])], urls: [page, try ctx.fixture("/nav/b.html")])
        ctx.onCleanup { await d.e2eDeleteWorkspace(id: ids.ws) }
        let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: ids["t"]), "tab id")), "page")
        let b = try await WebKitRoutingE2ESuites.shown(ctx, app, d, w, ids["t"])
        try ctx.require(b.pageEngine == .webkit, "listed: WebKit")
        try await ctx.waitUntil("the page's picture is taken", timeout: 15) { comebacks.pictures.picture(for: tab.id)?.isOf(tab.url) == true }
        try await ctx.clickRow(d, w, ids["o"])
        _ = try await ctx.readyBrowser(d, w, ids["o"])
        await ctx.sleep(0.5)
        _ = try? await URLSession.shared.data(from: try ctx.fixture("/__next", ["path": page.path, "delay": "3000"]))
        ctx.expect(app.runtime.freeHiddenPage(tab), "freed")
        try await ctx.clickRow(d, w, ids["t"])
        try await ctx.waitUntil("its picture shows while it comes back", timeout: 2) { tab.liveState.comeback?.phase == .coming }
        await ctx.sleep(0.3)
        ctx.capture(w, "webkit-comeback")
        try await ctx.waitUntil("the live page takes over", timeout: 15) { tab.liveState.comeback == nil }
        ctx.expectEqual(app.runtime.browser(for: tab)?.pageEngine, .webkit, "still WebKit")
      }

      // Task Manager measures a WebKit page (its web content process, outside Dew's own tree) and lists WebKit's shared
      // network process; End process ends the page's process with no crash card, and the page loads again at once
      // (pictures of the window, light and dark; before, the page's row had dashes).
      s.test("task manager: a WebKit page's row has its memory and CPU; End process reloads it with no crash card", timeout: 120,
             requires: web) { ctx in
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let (tab, b) = try await Self.page(ctx, app, d, w, "/nav/a.html")
        let runtime = app.runtime
        var crashes = 0
        let crashedBefore = runtime.onPageCrash
        runtime.onPageCrash = { reason in
          crashes += 1
          crashedBefore?(reason)
        }
        ctx.onCleanup {
          runtime.onPageCrash = crashedBefore
          TaskManagerWindow.shown?.window.close()
        }
        let env = try ctx.unwrap(app.commandSystem, "command system").env
        env.run(.showTaskManager)
        try await ctx.waitUntil("its window", timeout: 5) { TaskManagerWindow.shown?.window.isVisible == true }
        let manager = try ctx.unwrap(TaskManagerWindow.shown, "Task Manager")
        let rowID = "page:\(tab.id.uuidString)"
        @MainActor func waitForList(_ what: String, timeout: TimeInterval = 15, _ ok: (TaskList) -> Bool) async throws -> TaskList {
          let end = Date().addingTimeInterval(timeout)
          while true {
            await manager.refresh()
            if let list = manager.list, ok(list) { return list }
            guard Date() < end else { throw E2EFailure(description: "\(what): not within \(Int(timeout)) s") }
            await ctx.sleep(0.5)
          }
        }
        let pid = try ctx.unwrap(EngineSuites.pageProcessID(b), "the page's web content process")
        let list = try await waitForList("the page's row, measured, with CPU") { list in
          list.row(rowID).map { $0.measured && $0.memoryBytes > 0 && $0.cpu != nil } ?? false
        }
        let row = try ctx.unwrap(list.row(rowID), "its row")
        ctx.expectEqual(row.pids, [pid], "its web content process")
        ctx.expectEqual(row.endablePID, pid, "End process ends it")
        ctx.log("the page: \(TaskList.memoryText(row.memoryBytes)); WebKit rows: \(list.rows.filter { $0.title.hasPrefix("WebKit") }.map(\.label))")
        ctx.expect(list.rows.contains { $0.label == "Utility: WebKit network" && $0.memoryBytes > 0 }, "WebKit's network process, its own row")
        let scheme = app.colorScheme
        ctx.onCleanup { app.colorScheme = scheme }
        manager.select([rowID])
        for look in [ColorSchemeSetting.dark, .light] {
          app.colorScheme = look
          await ctx.sleep(0.8)
          _ = ctx.capture(manager.window, "webkit-task-manager-\(look == .light ? "light" : "dark")")
        }

        manager.endPicked()
        try await ctx.waitUntil("its process gone", timeout: 5) { !ClosedWindowMemory.isRunning(pid) }
        _ = try await waitForList("loaded again in a new process") { list in
          list.row(rowID).map { $0.endablePID != nil && $0.endablePID != pid } ?? false && !tab.liveState.isCrashed && tab.liveState.trouble == nil
        }
        ctx.expect(tab.liveState.trouble == nil, "no crash card")
        ctx.expectEqual(crashes, 0, "not counted as a crash")
        ctx.expectEqual(runtime.browser(for: tab).map { $0 === b }, true, "the same page, its history kept")
      }

      // The floating sidebar out over a WebKit page: the page under its panel hears no pointer (a box under the panel
      // doesn't light as the pointer crosses it, and no moves reach the page), as a Chromium page's; once it goes, the
      // page has the pointer back. The pointer starts off the box: WebKit keeps an element's hover when the pointer
      // leaves the page (as Safari does), so a box lit before stays lit. The real pointer: only with the app in front.
      s.test("hover: a WebKit page under the floating sidebar hears no pointer; it has it back once the sidebar goes", timeout: 90,
             requires: web.union([.foreground])) { ctx in
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let floating = app.layout.leftPanelFloatingEnabled, showing = app.layout.showLeftPanel
        ctx.onCleanup { app.setLeftPanel(showing: showing, floating: floating) }
        app.setLeftPanel(showing: false, floating: true)
        let (_, b) = try await Self.page(ctx, app, d, w, "/cursor/hover.html")
        // The box where the panel comes out, clear of the page's left edge.
        _ = try await Self.pageWorld(b, "(() => { const s = document.getElementById('box').style; s.left = '60px'; s.width = '200px'; return true; })()")
        try await ctx.env.ensureForeground(w)
        await ctx.sleep(0.6)
        @MainActor func page() -> NSRect { b.view.convert(b.view.bounds, to: nil) }
        @MainActor func moves() async -> Int { ((try? await Self.pageWorld(b, "window.__moves")) as? Int) ?? -1 }
        @MainActor func lit() async -> Bool { ((try? await Self.pageWorld(b, "document.getElementById('box').matches(':hover')")) as? Bool) ?? false }
        @MainActor func pointer(to p: NSPoint) async {
          for dx in [8.0, 4.0, 0.0] {
            await E2EInput.hover(to: NSPoint(x: p.x + dx, y: p.y), in: w)
            await ctx.sleep(0.03)
          }
          await ctx.sleep(0.3)
        }
        await pointer(to: NSPoint(x: page().midX, y: page().midY))
        try await ctx.waitUntil("the page hears the pointer off the box", timeout: 3) { await moves() > 0 }
        ctx.expect(!(await lit()), "off the box, it isn't lit")
        await pointer(to: NSPoint(x: 0.5, y: page().midY))
        try await ctx.waitUntil("the floating sidebar comes out", timeout: 3) { app.layout.showLeftPanel }
        await ctx.sleep(0.5)
        let panel = NSPoint(x: page().minX + 110, y: page().midY)
        try ctx.require(page().contains(panel), "the panel's point is over the page")
        let before = await moves()
        await pointer(to: panel)
        await pointer(to: NSPoint(x: panel.x + 20, y: panel.y + 30))
        await pointer(to: NSPoint(x: panel.x - 10, y: panel.y - 40))
        let shielded = await moves()
        ctx.expect(!(await lit()), "under the panel, the box under the pointer isn't lit")
        ctx.expectEqual(shielded, before, "and no pointer moves reach the page")
        _ = ctx.capture(w, "webkit-hover-under-sidebar")
        let under = await moves()

        withAppAnimation(.fastSnap) { app.layout.showLeftPanel = false }
        await ctx.sleep(0.6)
        await pointer(to: NSPoint(x: page().minX + 160, y: page().midY))
        await pointer(to: NSPoint(x: page().minX + 170, y: page().midY + 10))
        try await ctx.waitUntil("the sidebar away, the box lights under the pointer", timeout: 3) { await lit() }
        ctx.expect(await moves() > under, "and the page hears the pointer's moves")
      }

      // A WebKit page's own icon, as a Chromium page's: its `<link rel=icon>`, on its row; the next page's its own; one the
      // page changes later follows (before, a WebKit page had no icon of its own).
      s.test("favicon: a WebKit page's row shows the page's own icon, and follows a change", timeout: 60, requires: web) { ctx in
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let (tab, b) = try await Self.page(ctx, app, d, w, "/nav/a.html")
        let page = try ctx.unwrap(b.state.url, "its address")
        func icon(_ color: String) -> URL? { URL(string: "/favicon.png?color=\(color)", relativeTo: page)?.absoluteURL }
        try await ctx.waitUntil("its own icon", timeout: 5) { b.state.faviconURL == icon("e11d48") && tab.faviconURL == icon("e11d48") }
        await ctx.sleep(1)
        _ = ctx.capture(w, "webkit-favicon")
        b.load(try ctx.fixture("/nav/b.html"))
        try await ctx.waitUntil("the next page's own", timeout: 10) { tab.faviconURL == icon("2563eb") }
        _ = try await Self.pageWorld(b, "(document.querySelector('link[rel=icon]').href = '/favicon.png?color=16a34a', true)")
        try await ctx.waitUntil("a change the page makes", timeout: 5) { tab.faviconURL == icon("16a34a") }
      }

      // Fit page width on a WebKit page, as on a Chromium page: a page 28 px wider than its pane fits it (no side scroll),
      // the site's zoom unchanged; a zoom of the person's own ends it (before, a WebKit page had no fit).
      s.test("fit page width: a WebKit page a little too wide fits its pane, its site zoom unchanged; a zoom ends it", timeout: 60,
             requires: web) { ctx in
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let automatic = app.preferences.automaticPageWidthFit
        ctx.onCleanup { app.setBoolPreference(.automaticPageWidthFit, automatic) }
        app.setBoolPreference(.automaticPageWidthFit, false)
        let (_, b) = try await Self.page(ctx, app, d, w, "/nav/a.html")
        ctx.expect(b.supportsPageWidthFit, "a WebKit page can fit")
        try await ctx.waitUntil("ready to fit", timeout: 5) { b.canFitPageWidth }
        // Side scroll, in CSS px; a fit can leave the page a pixel narrower than its pane (none then either).
        let pan = "Math.max(0, document.scrollingElement.scrollWidth - document.scrollingElement.clientWidth)"
        _ = try await Self.pageWorld(b, """
          (() => {
            document.head.querySelector('link[rel=stylesheet]')?.remove();
            document.documentElement.style.cssText = 'margin:0;padding:0;overflow-x:auto';
            document.body.style.cssText = 'margin:0;padding:0;color:#14202a;background:#eaf1f5;font:18px system-ui';
            document.body.innerHTML = `<main style="box-sizing:border-box;padding:32px 0 32px 32px">
              <button id="edge" style="float:right">Right edge</button><h1>Page width fit</h1>
              <p>This document is 28 pixels wider than the pane at Actual Size.</p><div style="height:110vh"></div></main>`;
            document.querySelector('main').style.width = (document.scrollingElement.clientWidth + 28) + 'px';
            return true;
          })()
          """)
        ctx.expectEqual(try await Self.pageWorld(b, pan) as? Int, 28, "28 CSS px of side scroll")
        await ctx.sleep(0.5)
        _ = ctx.capture(w, "webkit-fit-width-actual-size")

        b.fitPageWidth()
        try await ctx.waitUntil("it fits", timeout: 8) { b.state.pageWidthFitFactor != nil }
        let factor = try ctx.unwrap(b.state.pageWidthFitFactor, "its fit")
        ctx.log("fitted at \(String(format: "%.3f", factor))")
        ctx.expect(factor < 1 && factor >= 0.95, "a fit a little under Actual Size", "\(factor)")
        ctx.expectEqual(try await Self.pageWorld(b, pan) as? Int, 0, "no side scroll")
        ctx.expectEqual(b.state.zoomLevel, 0, "the site's zoom unchanged")
        await ctx.sleep(0.5)
        _ = ctx.capture(w, "webkit-fit-width-fitted")

        b.setZoomLevel(1)
        try await ctx.waitUntil("a zoom ends it", timeout: 3) { b.state.pageWidthFitFactor == nil }
        b.setZoomLevel(0)
      }

      // Back after an engine switch: the Chromium page a link to a WebKit page left is frozen in place, not closed; Back
      // brings it back with its whole history, and Forward returns to the WebKit page, frozen the same way.
      s.test("back after a switch: Back from a WebKit page brings back the Chromium page it left with its history; Forward returns",
             timeout: 120, requires: web) { ctx in
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let f = try ctx.unwrap(ctx.fixtures, "fixtures")
        guard app.runtime.engine.canDiscardPages else { try ctx.skip("this engine can't free a page in place") }
        let (tab, chromium) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/nav/a.html", alt: true)
        ctx.expectEqual(chromium.pageEngine, .chromium, "unlisted: Chromium")
        let a = f.url("/nav/a.html", alt: true), b = f.url("/nav/b.html", alt: true), c = f.url("/nav/c.html", alt: true)
        // As a person's clicks: Chromium's Back skips an entry its page left with no user gesture.
        for url in [b, c] {
          _ = try await ctx.js(chromium, "(setTimeout(() => { location.href = \(WebKitRoutingE2ESuites.quoted(url.absoluteString)) }, 0), 1)",
                               userGesture: true)
          _ = try await WebKitRoutingE2ESuites.navigate(ctx, app, tab, to: url, in: .chromium, alreadyGoing: true)
        }
        let webKit = try await WebKitRoutingE2ESuites.navigate(ctx, app, tab, to: f.url("/nav/a.html"), in: .webkit)
        try await ctx.waitUntil("the Chromium page frozen in place", timeout: 10) { chromium.state.isDiscarded }
        // An Allow this time on the WebKit page: it lasts while the page shows its site, not while it's frozen.
        let engine = try ctx.unwrap(app.runtime.engine.routing?.webKit as? WebKitBrowserEngine, "the WebKit engine")
        let site = try ctx.fixture("/")
        engine.siteDecisions.allowOnce(.geolocation, origin: site, profile: webKit.profile)
        engine.visitsChanged()
        ctx.expect(engine.siteDecisions.isAllowedOnce(.geolocation, origin: site, profile: webKit.profile), "allowed during the visit")

        for (url, what) in [(c, "c"), (b, "b"), (a, "a")] {
          // A page brought back loads its entry again: Back is there once it says so.
          try await ctx.waitUntil("Back to \(what) is there", timeout: 10) { app.runtime.canGoBack(tab) }
          app.runtime.goBack(tab)
          let now = try await WebKitRoutingE2ESuites.navigate(ctx, app, tab, to: url, in: .chromium, alreadyGoing: true)
          ctx.expect(now === chromium, "Back to \(what): the page the switch left")
        }
        try await ctx.waitUntil("the WebKit page frozen too", timeout: 10) { webKit.state.isDiscarded }
        ctx.expect(!engine.siteDecisions.isAllowedOnce(.geolocation, origin: site, profile: webKit.profile),
                   "the visit ended with the page frozen: a new page of the site asks again")
        for (url, what) in [(b, "b"), (c, "c")] {
          try await ctx.waitUntil("Forward to \(what) is there", timeout: 10) { tab.liveState.canGoForward }
          app.runtime.goForward(tab)
          _ = try await WebKitRoutingE2ESuites.navigate(ctx, app, tab, to: url, in: .chromium, alreadyGoing: true)
          ctx.log("forward to \(what)")
        }
        try await ctx.waitUntil("Forward to the WebKit page is there", timeout: 10) { tab.liveState.canGoForward }
        app.runtime.goForward(tab)
        let ahead = try await WebKitRoutingE2ESuites.navigate(ctx, app, tab, to: f.url("/nav/a.html"), in: .webkit, alreadyGoing: true)
        ctx.expect(ahead === webKit, "Forward: the WebKit page Back left")
      }

      // A WebKit page an engine switch keeps for Back is no tab for extensions meanwhile: its stand-in goes, so an
      // extension's tabs.query lists the tab once; brought back, the page has a stand-in again.
      s.test("back after a switch: an extension lists the tab once while its WebKit page is kept for Back, and the page has a stand-in again once back",
             timeout: 150, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        guard app.runtime.engine.canDiscardPages else { try ctx.skip("this engine can't free a page in place") }
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-page-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        let f = try ctx.unwrap(ctx.fixtures, "fixtures")
        let (tab, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "kept-w"])
        let webKit = try ctx.unwrap(page as? WebKitBrowserHandle, "a WebKit page")
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        try await ctx.waitUntil("the probe in WebKit", timeout: 15) { host.statuses.first { $0.id == id }?.loaded == true }
        // The document that ran first may predate the probe: marked, so the wait is for the next one's content script.
        _ = try await ctx.js(page, "(window.__bppOld = true, true)")
        page.reload(ignoringCache: false)
        try await ctx.waitForJS(page, "!window.__bppOld && document.readyState !== 'loading' && document.documentElement.dataset.bppProbe === '\"top\"'",
                                timeout: 20)
        try await ctx.waitUntil("the WebKit page's stand-in ready", timeout: 15) { WebKitExtensionBridge.shared.isStandInReady(for: webKit) }
        @MainActor func listed(from asker: any BrowserHandle, _ marker: String) async throws -> Int {
          let urls = (try await WebKitExtensionBridgeE2ESuites.ask(ctx, asker, "tabs", key: "bpp_tabs"))["urls"].array ?? []
          return urls.filter { $0.string?.contains(marker) == true }.count
        }
        ctx.expectEqual(try await listed(from: page, "n=kept-w"), 1, "the WebKit page: one tab")

        // A switch to Chromium, as the bar's Load in Chromium makes (a WebKit page's link to another site keeps its visit).
        let other = f.url("/extension-matrix/light.html", ["n": "kept-c"], alt: true)
        app.runtime.switchEngine(tab, to: .chromium, url: other)
        let chromium = try await WebKitRoutingE2ESuites.navigate(ctx, app, tab, to: other, in: .chromium, alreadyGoing: true)
        try await ctx.waitUntil("the WebKit page kept for Back", timeout: 10) { webKit.state.isDiscarded }
        try await ctx.waitForJS(chromium, "document.readyState !== 'loading' && document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 20)
        ctx.expect(WebKitExtensionBridge.shared.standIn(for: webKit) == nil, "its stand-in went")
        // An extension loading meanwhile serves every page of the host: not this one while it's kept.
        let second = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-second-probe"))
        ctx.onCleanup { try? await extensions.uninstall(second) }
        await extensions.refresh()
        try await ctx.waitUntil("the second extension in WebKit", timeout: 15) { host.statuses.first { $0.id == second }?.loaded == true }
        await ctx.sleep(0.5)
        ctx.expect(WebKitExtensionBridge.shared.standIn(for: webKit) == nil, "no stand-in made for it by the extension's load")
        ctx.expectEqual(try await listed(from: chromium, "n=kept-w"), 0, "the page kept for Back isn't listed")
        ctx.expectEqual(try await listed(from: chromium, "n=kept-c"), 1, "the tab is listed once, as the Chromium page")

        try await ctx.waitUntil("Back is there", timeout: 10) { app.runtime.canGoBack(tab) }
        app.runtime.goBack(tab)
        let back = try await WebKitRoutingE2ESuites.navigate(ctx, app, tab, to: f.url("/extension-matrix/light.html", ["n": "kept-w"]),
                                                             in: .webkit, alreadyGoing: true)
        ctx.expect(back === webKit, "Back: the page kept")
        try await ctx.waitUntil("a stand-in again", timeout: 15) { WebKitExtensionBridge.shared.isStandInReady(for: webKit) }
        try await ctx.waitForJS(back, "document.readyState !== 'loading' && document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 20)
        ctx.expectEqual(try await listed(from: back, "n=kept-w"), 1, "listed again, once")
        // The Chromium page this Back left is kept too, frozen by Chromium's own discard: Chromium's tab model still
        // lists such a page (as a discarded tab). Logged, not pinned.
        ctx.log("kept Chromium page listed: \(try await listed(from: back, "n=kept-c"))")
      }

      // A WebKit page an engine switch freezes for Back ends its document's passkey requests, as a new document does: Dew's
      // passkey card goes with them, and doesn't stay over the Chromium page.
      s.test("back after a switch: a WebKit page's passkey card goes when the switch freezes the page", timeout: 90, requires: web) { ctx in
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        guard app.runtime.engine.canDiscardPages else { try ctx.skip("this engine can't free a page in place") }
        let f = try ctx.unwrap(ctx.fixtures, "fixtures")
        DRMRouteMatcher.e2eHosts.insert("localhost:\(try ctx.unwrap(try ctx.fixture("/").port, "fixture port"))")
        ctx.onCleanup { while app.cards.top != nil { app.cards.topList.dismiss() } }
        @MainActor func card() -> (any PasskeyRequest)? {
          if case .passkey(let r)? = app.cards.top { return r } else { return nil }
        }
        var rp = URLComponents(url: try ctx.fixture("/dialogs/passkey-rp.html"), resolvingAgainstBaseURL: false)!
        rp.host = "localhost"
        let url = try ctx.unwrap(rp.url, "localhost URL")
        let tree = try await ctx.workspace(d, "Passkey switch", tree: [("page", [])], urls: [url])
        let id = tree["page"]
        try await ctx.clickRow(d, w, id)
        let b = try await ctx.readyBrowser(d, w, id, fixtureReady: false, timeout: 30)
        let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page tab")
        let webKit = try ctx.unwrap(b as? WebKitBrowserHandle, "a WebKit page")
        try await ctx.waitForJS(b, "!!document.getElementById('create')", timeout: 15)
        _ = try await ctx.js(b, "(document.getElementById('create').click(), true)", userGesture: true)
        try await ctx.waitUntil("Dew's passkey card", timeout: 10) { card() != nil }

        let other = f.url("/nav/a.html", [:], alt: true)
        app.runtime.switchEngine(tab, to: .chromium, url: other)
        _ = try await WebKitRoutingE2ESuites.navigate(ctx, app, tab, to: other, in: .chromium, alreadyGoing: true)
        try await ctx.waitUntil("the WebKit page kept for Back", timeout: 10) { webKit.state.isDiscarded }
        try await ctx.waitUntil("its passkey card went with its request", timeout: 5) { card() == nil }
      }

      // Lazy Search's spare page with WebKit for everything: a WebKit page, its process started, which the next new page
      // takes and loads in (before, the spare was Chromium's only, so a WebKit page started cold).
      s.test("spare page: with WebKit for everything, Lazy Search's spare is a WebKit page the next page loads in", timeout: 60,
             requires: web) { ctx in
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let routing = app.runtime.webKitRouting
        let choice = routing.defaultChoice
        ctx.onCleanup {
          app.runtime.discardSpareBrowser()
          routing.setDefaultChoice(choice)
        }
        routing.setDefaultChoice(.webkit)
        let (first, _) = try await Self.page(ctx, app, d, w, "/nav/a.html")
        let ws = try ctx.unwrap(first.workspace, "its workspace")
        app.runtime.armSpareBrowser(for: app.runtime.expectedProfile(for: first), preferredSize: w.contentLayoutRect.size, after: .zero)
        try await ctx.waitUntil("a spare page", timeout: 5) { app.runtime.spareHandle != nil }
        let spare = try ctx.unwrap(app.runtime.spareHandle, "the spare")
        ctx.expectEqual(spare.pageEngine, .webkit, "a WebKit spare")
        try await ctx.waitUntil("its process started", timeout: 10) { spare.mainRendererProcessID != nil }
        let started = spare.mainRendererProcessID
        let tab = try ctx.unwrap(app.actions.createTab(in: ws, url: try ctx.fixture("/nav/b.html"), switchToTab: true), "a new page")
        let b = try ctx.unwrap(app.runtime.ensureBrowser(for: tab), "its page")
        ctx.expect(b === spare, "the new page is the spare")
        try await ctx.waitUntil("it loads", timeout: 15) { b.state.url?.path == "/nav/b.html" && !b.state.isLoading }
        ctx.expectEqual(b.pageEngine, .webkit, "in WebKit")
        // What the spare is for: the page loads in the process it started, not one WebKit swaps in for the site.
        ctx.log("spare process kept: \(b.mainRendererProcessID == started)")
        ctx.expectEqual(b.mainRendererProcessID, started, "the page loads in the spare's own process")
      }

      // Developer mode on a WebKit page: Run this page without Dew takes Dew's scripts out of its documents and refuses
      // the app's script calls until it's turned off or the page goes to another site; Slow motion plays its animations
      // slower, by script (before, both were for Chromium pages only).
      s.test("developer mode: a WebKit page runs without Dew until it leaves the site, and Slow motion slows its animations",
             timeout: 120, requires: web) { ctx in
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let prefs = app.services.preferences
        let routing = app.runtime.webKitRouting
        let choice = routing.defaultChoice
        let (wasOn, wasShown, speed) = (prefs.developerMode, prefs.developerModeShown, prefs.developerSpeedFactor)
        let wholeClock = prefs.developerSlowsWholeClock
        ctx.onCleanup {
          app.setDeveloperSpeedFactor(speed)
          app.setDeveloperSlowsWholeClock(wholeClock)
          prefs.developerModeShown = wasShown
          app.setBoolPreference(.developerMode, wasOn)
          app.services.developer.settingChanged()
          routing.setDefaultChoice(choice)
        }
        prefs.developerModeShown = true
        app.setBoolPreference(.developerMode, true)
        app.services.developer.settingChanged()
        let (tab, b) = try await Self.page(ctx, app, d, w, "/nav/a.html")
        let page = try ctx.unwrap(b as? WebKitBrowserHandle, "a WebKit page")
        // Dew's scripts in its documents: all but the extensions' (E2E's probe extension's), which WebKit keeps in the page.
        let all = { page.webView.configuration.userContentController.userScripts.map { $0 } }  // a copy: it's live
        let scripts = { all().filter { script in !page.keptScripts.contains { $0 === script } }.count }
        let eachOnce = { Set(all().map(ObjectIdentifier.init)).count == all().count }
        let withDewScripts = all()
        let withDew = withDewScripts.count
        ctx.expect(withDew > 0, "Dew's scripts in its documents")
        ctx.expect(app.activePageHasPage && !app.activePageIsChromium, "a WebKit page in front: Run this page without Dew is there for it")
        // The command bar's Developer section on it (before, its rows were grayed on a WebKit page).
        let system = try ctx.unwrap(app.commandSystem, "command system")
        let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
        system.env.run(.lazySearchCommands)
        try await ctx.waitUntil("the command bar", timeout: 3) { c.e2eIsCommandBarOpen }
        system.currentLazySearchModel?.searchText = "developer"
        try await ctx.waitUntil("its rows", timeout: 5) { c.e2eCommandBarResults().contains { $0.title == "Run this page without Dew" } }
        do {
          let wasKey = app.isKeyWindow
          app.isKeyWindow = true
          defer { app.isKeyWindow = wasKey }
          try await E2EWindowHelpers.captureBothAppearances(ctx, w, "webkit-developer-command-bar", always: true)
        }
        system.env.modals.dismiss()
        await ctx.sleep(0.4)

        app.performDeveloperAction(.runWithoutDew)
        try await ctx.waitUntil("it runs without Dew", timeout: 5) { tab.liveState.runsWithoutDewSite != nil }
        try await ctx.waitUntil("reloaded", timeout: 15) { !b.state.isLoading && b.state.mainContentLoadedAt != nil }
        ctx.expectEqual(scripts(), 0, "none of Dew's scripts")
        // Counted again without the extensions' scripts, which stay in the page as they were (none twice).
        let kept = page.keptScripts
        let dewCount = withDewScripts.filter { script in !kept.contains { $0 === script } }.count
        // Where WebKit pages run extensions, E2E's probe extension has its content scripts in the page: without them the
        // checks of "each once" would hold however the scripts were put back.
        ctx.expect(!page.capabilities.runsExtensions || !kept.isEmpty, "the probe extension's content scripts are in the page")
        ctx.expect(eachOnce() && kept.allSatisfy { script in withDewScripts.contains { $0 === script } },
                   "the extensions' scripts stay, each once")
        // Dew's field scripts given again meanwhile (a change to the passkey store, out and back): they wait with the rest,
        // none in the page, and come back once each (`Dew's scripts back`, below).
        let engineRouting = try ctx.unwrap(app.runtime.engine.routing, "WebKit routing")
        let passwords = try ctx.unwrap(app.passwords, "the password manager")
        ctx.onCleanup { engineRouting.setWebKitPasskeyStore(passwords.passkeyService) }
        engineRouting.setWebKitPasskeyStore(nil)
        engineRouting.setWebKitPasskeyStore(passwords.passkeyService)
        ctx.expectEqual(scripts(), 0, "a change to Dew's scripts meanwhile puts none in the page")
        var refused = false
        do { _ = try await b.evaluateJavaScript("1") } catch { refused = "\(error)".contains(DeveloperMode.refusedWithoutDew) }
        ctx.expect(refused, "the app's script calls refused")
        let own = try await DeveloperMode.$bypassesNoDewGate.withValue(true) { try await b.evaluateJavaScript("location.pathname") }
        ctx.expectEqual(own, "\"/nav/a.html\"", "developer mode's own still reads it")
        try await ctx.waitUntil("its toast", timeout: 3) { app.toasts.toasts.contains { $0.id == DeveloperNoDewNotice.toastID(tab.id) } }
        // As it looks in front (a background run's window isn't key, and the toasts draw only in the key window).
        let wasKey = app.isKeyWindow
        app.isKeyWindow = true
        app.toasts.isHovered = true
        try await E2EWindowHelpers.captureBothAppearances(ctx, w, "webkit-run-without-dew-toast", always: true)
        app.isKeyWindow = wasKey
        app.toasts.isHovered = false

        // Same site: still without Dew. Another site (WebKit for everything keeps it a WebKit page): Dew's scripts back.
        let f = try ctx.unwrap(ctx.fixtures, "fixtures")
        // The test reads the page as developer mode does: a page without Dew refuses the app's own script calls.
        try await DeveloperMode.$bypassesNoDewGate.withValue(true) {
          _ = try await WebKitRoutingE2ESuites.navigate(ctx, app, tab, to: f.url("/nav/b.html"), in: .webkit)
        }
        ctx.expect(tab.liveState.runsWithoutDewSite != nil && scripts() == 0, "the same site: still without Dew")
        routing.setDefaultChoice(.webkit)
        // Another site: the fixtures' other host (their second origin is the same host on another port, the same site).
        var elsewhere = try ctx.unwrap(URLComponents(url: f.url("/nav/a.html"), resolvingAgainstBaseURL: false), "the page's address")
        elsewhere.host = elsewhere.host == "localhost" ? "127.0.0.1" : "localhost"
        let otherSite = try ctx.unwrap(elsewhere.url, "the other site's page")
        let other = try await DeveloperMode.$bypassesNoDewGate.withValue(true) {
          try await WebKitRoutingE2ESuites.navigate(ctx, app, tab, to: otherSite, in: .webkit)
        }
        try await ctx.waitUntil("back with Dew", timeout: 5) { tab.liveState.runsWithoutDewSite == nil }
        ctx.expect(other === b, "the same WebKit page")
        ctx.expectEqual(scripts(), dewCount, "Dew's scripts back")
        ctx.expect(eachOnce(), "no script in the page twice")
        ctx.expectEqual(try await b.evaluateJavaScript("1"), "1", "the app's script calls answered")

        // Slow motion: an animation in the page plays at a quarter of its rate, and at its own once Normal again.
        _ = try await b.evaluateJavaScript("(window.__a = document.body.animate([{opacity: 0}, {opacity: 1}], {duration: 100000, iterations: Infinity}), true)")
        app.setDeveloperSlowsWholeClock(true)
        app.setDeveloperSpeedFactor(4)
        try await ctx.waitUntil("the page slowed", timeout: 5) { app.services.developer.slowMotion.count >= 1 }
        _ = try await ctx.waitForJS(b, "window.__a.playbackRate === 0.25", timeout: 5)
        app.setDeveloperSpeedFactor(1)
        _ = try await ctx.waitForJS(b, "window.__a.playbackRate === 1", timeout: 5)
      }

      // Dew's own scripts in a WebKit page's world run without `eval`, which a page's policy can refuse there: they
      // answer as on a page with no policy. An expression is awaited and its error is the caller's; statements can run
      // twice (their `let` names stay in them), and their `var` names are the page's. With them, the checks that
      // lift an engine switch's cover and offer translation.
      s.test("page scripts: Dew's scripts answer on a WebKit page whose policy refuses eval: a value, a promise, an error, statements twice",
             timeout: 60, requires: web) { ctx in
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let (_, b) = try await Self.page(ctx, app, d, w, "/webkit-scripts/strict.html")
        ctx.expectEqual(try await b.evaluateJavaScript("document.title"), "\"A page that refuses eval\"", "an expression")
        ctx.expectEqual(try await b.evaluateJavaScript("Promise.resolve(5)"), "5", "a promise, awaited")
        ctx.expectEqual(try await b.evaluateJavaScript("void 0"), nil, "undefined")
        var rejected: Error?
        do { _ = try await b.evaluateJavaScript("Promise.reject(new Error('boom'))") } catch { rejected = error }
        ctx.expect(rejected.map { "\($0)".contains("boom") } == true, "a rejection is the caller's error", rejected.map { "\($0)" } ?? "it answered")
        var thrown: Error?
        do { _ = try await b.evaluateJavaScript("throw new Error('bang')") } catch { thrown = error }
        ctx.expect(thrown.map { "\($0)".contains("bang") } == true, "a throw is the caller's error", thrown.map { "\($0)" } ?? "it answered")
        ctx.expectEqual(try await b.evaluateJavaScript("let a = 1; a + 1"), "2", "statements")
        ctx.expectEqual(try await b.evaluateJavaScript("let a = 1; a + 1"), "2", "the same statements again")
        ctx.expectEqual(try await b.evaluateJavaScript("var kept = 3; kept * 2"), "6", "var statements")
        ctx.expectEqual(try await b.evaluateJavaScript("kept"), "3", "a var is the page's")
        // Statements that end in a promise aren't awaited: they say so, never "no value".
        var unreturnable: Error?
        do { _ = try await b.evaluateJavaScript("const x = 1; Promise.resolve(x)") } catch { unreturnable = error }
        ctx.expect(unreturnable is WebKitScriptSource.Unreturnable, "statements ending in a promise say they can't hand it back",
                   unreturnable.map { "\($0)" } ?? "it answered")
        ctx.expectEqual(try await b.evaluateJavaScript("navigator.userActivation.isActive", userGesture: true), "true", "with a user gesture")
        ctx.expect(await b.drewSomething(), "the draw check answers")
        ctx.expect(await b.sampleLanguage() != nil, "the language sample answers")
      }

      // A page that replaces `eval` doesn't get Dew's scripts through it. (It can still replace what a script calls,
      // `JSON.stringify` among them, as before.)
      s.test("page scripts: a WebKit page that replaces eval doesn't get Dew's scripts through it", timeout: 60, requires: web) { ctx in
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let (_, b) = try await Self.page(ctx, app, d, w, "/webkit-scripts/replaced-eval.html")
        ctx.expectEqual(try await b.evaluateJavaScript("document.title"), "\"A page that replaces eval\"", "an expression")
        ctx.expectEqual(try await b.evaluateJavaScript("let a = 1; a + 1"), "2", "statements")
        ctx.expectEqual(try await b.evaluateJavaScript("window.evalCalls"), "0", "the page's eval was never called")
      }

      // `dew` on such a page: `js` answers, errors as errors; click and type (which first ask whether the page is
      // hidden) reach it.
      s.test("page scripts: dew js, click and type work on a WebKit page whose policy refuses eval", timeout: 90, requires: web) { ctx in
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
        let (dew, _) = try await UISuites().dewTool(ctx, delegate)
        let (tab, b) = try await Self.page(ctx, app, d, w, "/webkit-scripts/strict.html")
        let id = tab.id.uuidString
        let title = await dew(["js", "--tab", id, "document.title"])
        ctx.expect(title.status == 0 && title.stdout.contains("A page that refuses eval"), "dew js answers", title.stderr)
        for run in 1...2 {
          let statements = await dew(["js", "--tab", id, "let a = 1; a + 1"])
          ctx.expect(statements.status == 0 && statements.stdout.contains("2"), "dew js statements, run \(run)", statements.stderr)
        }
        let thrown = await dew(["js", "--tab", id, "throw new Error('bang')"])
        ctx.expect(thrown.status != 0 && thrown.stderr.contains("JavaScript error: Error: bang"), "dew js says the error as on a Chromium page",
                   thrown.stderr)
        let promised = await dew(["js", "--tab", id, "const x = 1; (async () => x + 1)()"])
        ctx.expect(promised.status != 0 && promised.stderr.contains("the script ran") && promised.stderr.contains("one expression"),
                   "dew js says the script ran, and to write it as one expression", promised.stderr)
        let awaited = await dew(["js", "--tab", id, "(async () => { const x = 1; return x + 1; })()"])
        ctx.expect(awaited.status == 0 && awaited.stdout.contains("2"), "as one expression it's awaited", awaited.stderr)
        let clicked = await dew(["click", "#button", "--tab", id])
        ctx.expect(clicked.status == 0, "dew click", clicked.stderr)
        _ = try await ctx.waitForJS(b, "document.getElementById('button').textContent === 'Pressed'", timeout: 5)
        let typed = await dew(["type", "Ada", "--into", "#name", "--tab", id])
        ctx.expect(typed.status == 0, "dew type", typed.stderr)
        _ = try await ctx.waitForJS(b, "document.getElementById('name').value === 'Ada'", timeout: 5)
      }
    }]
  }

  /// A new workspace with one page at fixture `path` on the listed origin, shown, loaded, in WebKit.
  @MainActor static func page(_ ctx: E2EContext, _ app: AppState, _ d: any E2EShellDriving, _ w: NSWindow, _ path: String,
                              query: [String: String] = [:]) async throws -> (BrowserTab, any BrowserHandle) {
    let (tab, b) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, path, query: query)
    try ctx.require(b.pageEngine == .webkit, "the listed page opened in WebKit")
    try await ctx.waitUntil("the WebKit page shows", timeout: 15) {
      !b.state.isLoading && !b.state.awaitsFirstDraw && app.runtime.shownView(for: tab) === b.view
    }
    return (tab, b)
  }

  /// `expression` in the page's own world, without waiting on anything the page is blocked in (a value now).
  @MainActor static func pageWorld(_ b: any BrowserHandle, _ expression: String) async throws -> Any? {
    try await WebKitRoutingE2ESuites.js(b, expression)
  }
}
