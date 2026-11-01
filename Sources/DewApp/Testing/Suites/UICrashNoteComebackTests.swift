import AppKit
import DewCore
import DewEngine

/// The note after a crash (`CrashNoteCard`) and a freed page's comeback with its last picture
/// (`PageComebackOverlay`). Screenshots in light and dark.
extension UISuites {
  func addCrashNoteTests(_ s: E2ESuite) {
    s.test("crashnote: after Dew quit unexpectedly the note shows under the pages, before the update card; Show report opens Finder on the report; never twice",
           requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let bundleID = try ctx.unwrap(Bundle.main.bundleIdentifier, "bundle id")
      let appName = Bundle.main.executableURL?.lastPathComponent ?? "Dew"
      let previousScheme = app.preferences.colorScheme
      let previousUpdate = app.readyUpdateVersion
      var finder: [(url: URL, isReport: Bool)] = []
      let show = CrashNoteFinder.show
      CrashNoteFinder.show = { finder.append(($0, $1)) }
      ctx.onCleanup {
        CrashNoteFinder.show = show
        app.colorScheme = previousScheme
        app.readyUpdateVersion = previousUpdate
        app.crashNote = CrashNote.pending(in: app.defaults)
      }
      // A made-up previous run of this app and its crash report, in a folder of the test's own.
      let root = URL(fileURLWithPath: "/tmp/u3-note-e2e-\(UUID().uuidString.prefix(8))", isDirectory: true)
      let reports = root.appendingPathComponent("DiagnosticReports", isDirectory: true)
      try FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
      ctx.onCleanup { try? FileManager.default.removeItem(at: root) }
      let boot = CrashReports.currentRun().bootSession
      let launched = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 3600)
      let run = CrashReports.Run(pid: 4242, launchedAt: launched, bootSession: boot)
      let file = reports.appendingPathComponent("\(appName)-2026-10-30-101010.ips")
      try Data(Self.crashReport(bundleID: bundleID, appName: appName, pid: 4242, launched: launched, boot: boot ?? "").utf8).write(to: file)

      // An update waits too: the note shows first, the update card once it's acted on.
      app.readyUpdateVersion = "9.9.9"
      app.colorScheme = .light
      await AppDelegate.lookAtPreviousRun(run, in: [reports], appName: appName, appBundleID: bundleID, app: app)
      ctx.expectEqual(app.crashNote?.kind, .appQuit, "the run's crash report was found")
      @MainActor func resolved(_ path: String?) -> String? { path.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } }
      ctx.expectEqual(resolved(app.crashNote?.reportPath), resolved(file.path), "with its path")
      try await ctx.waitUntil("the note under the pages", timeout: 3) { E2EViewFrames.frame("sidebar.crashNote", in: w) != nil }
      // The update card was showing: it gives way (its 0.2 s exit) to the note.
      try await ctx.waitUntil("the update card waits under it", timeout: 2) { E2EViewFrames.frame("sidebar.updateReady.restart", in: w) == nil }
      ctx.expect(E2EViewFrames.frame("sidebar.crashNote.showReport", in: w) != nil, "Show report")
      let card = try ctx.unwrap(E2EViewFrames.frame("sidebar.crashNote", in: w), "the card")
      ctx.log("card \(Int(card.width))×\(Int(card.height)) pt")
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        await ctx.sleep(0.8)
        ctx.capture(w, "crash-note-app-\(scheme.rawValue)")
      }
      app.colorScheme = .light
      await ctx.sleep(0.5)

      let button = try ctx.unwrap(E2EViewFrames.frame("sidebar.crashNote.showReport", in: w), "Show report")
      await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: w)
      try await ctx.waitUntil("Finder asked to show the report", timeout: 3) { !finder.isEmpty }
      ctx.expectEqual(resolved(finder.first?.url.path), resolved(file.path), "the report")
      ctx.expect(finder.first?.isReport == true, "selected in its folder")
      try await ctx.waitUntil("the note goes", timeout: 3) { app.crashNote == nil && E2EViewFrames.frame("sidebar.crashNote", in: w) == nil }
      try await ctx.waitUntil("the update card shows in its place", timeout: 3) { E2EViewFrames.frame("sidebar.updateReady.restart", in: w) != nil }
      ctx.capture(w, "crash-note-acted-on-update-card")
      ctx.expect(CrashNote.pending(in: app.defaults) == nil, "not kept for the next launch")

      // Never twice: the same run looked at again shows nothing.
      await AppDelegate.lookAtPreviousRun(run, in: [reports], appName: appName, appBundleID: bundleID, app: app)
      ctx.expect(app.crashNote == nil, "never twice for that run")
      app.readyUpdateVersion = previousUpdate

      // Pages crashed (no report of theirs): "A page crashed last time", ✕ only.
      var pages = CrashReports.Run(pid: 4243, launchedAt: launched.addingTimeInterval(60), bootSession: boot)
      pages.pageCrashes = 2
      await AppDelegate.lookAtPreviousRun(pages, in: [reports], appName: appName, appBundleID: bundleID, app: app)
      ctx.expectEqual(app.crashNote?.kind, .pageCrashed, "the page note")
      try await ctx.waitUntil("the page note", timeout: 3) { E2EViewFrames.frame("sidebar.crashNote", in: w) != nil }
      ctx.expect(E2EViewFrames.frame("sidebar.crashNote.showReport", in: w) == nil, "no Show report: no report")
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        await ctx.sleep(0.8)
        ctx.capture(w, "crash-note-page-\(scheme.rawValue)")
      }
      let close = try ctx.unwrap(E2EViewFrames.frame("sidebar.crashNote.close", in: w), "✕")
      await E2EInput.click(at: NSPoint(x: close.midX, y: close.midY), in: w)
      try await ctx.waitUntil("✕ closes it", timeout: 3) { app.crashNote == nil && E2EViewFrames.frame("sidebar.crashNote", in: w) == nil }
      ctx.expect(finder.count == 1, "✕ opens nothing")
      ctx.expect(CrashNote.pending(in: app.defaults) == nil, "gone for good")
    }
  }

  /// A crash report in macOS's format with the fields `CrashReports` reads.
  static func crashReport(bundleID: String, appName: String, pid: Int32, launched: Date, boot: String) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSS Z"
    let launch = f.string(from: launched), capture = f.string(from: launched.addingTimeInterval(600))
    let header = #"{"app_name":"\#(appName)","timestamp":"\#(capture)","bundleID":"\#(bundleID)","bug_type":"309"}"#
    return header + "\n{\n  \"uptime\" : 1000,\n  \"captureTime\" : \"\(capture)\",\n  \"pid\" : \(pid),\n  \"procLaunch\" : \"\(launch)\",\n  \"bootSessionUUID\" : \"\(boot)\",\n  \"threads\" : []\n}\n"
  }

  func addComebackTests(_ s: E2ESuite) {
    s.test("comeback: a page freed to save memory shows its last picture at once with the light sweep until its live page has painted, then hands over; the band keeps its colour",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let comebacks = app.runtime.comebacks
      let previousScheme = app.preferences.colorScheme
      ctx.onCleanup { app.colorScheme = previousScheme }
      let page = try ctx.fixture("/comeback/page.html")
      let ids = try await ctx.workspace(d, "Comeback", tree: [("t", []), ("o", [])], urls: [page, try ctx.fixture("/nav/b.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ids.ws) }
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: ids["t"]), "tab id")), "page")
      let inPlace = app.runtime.keepsHistoryWhenFreeing
      ctx.log("freed \(inPlace ? "in place (patch 0009)" : "by closing its browser (no patch 0009): it reopens at its address")")

      var liveSince = Date.distantPast
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        try await ctx.clickRow(d, w, ids["t"])
        let browser = try await ctx.readyBrowser(d, w, ids["t"])
        @MainActor func band() -> String { String(describing: tab.liveState.toolbarAppearance) }
        @MainActor func dark() -> Bool { if case .solid(let c)? = tab.liveState.toolbarAppearance { return c.r < 0.3 } else { return false } }
        try await ctx.waitUntil("the band takes the page's dark header", timeout: 10) { browser.state.topEdgeSampled && dark() }
        let bandBefore = band()
        // Its picture is taken once it has settled (after a comeback, of the live page).
        try await ctx.waitUntil("the shown page's picture is taken", timeout: 10) {
          comebacks.pictures.picture(for: tab.id).map { $0.isOf(tab.url) && $0.takenAt > liveSince } ?? false
        }
        let picture = try ctx.unwrap(comebacks.pictures.picture(for: tab.id), "picture")
        ctx.log("\(scheme.rawValue): picture \(Int(picture.pixelSize.width))×\(Int(picture.pixelSize.height)) px for \(Int(picture.pointSize.width))×\(Int(picture.pointSize.height)) pt, \(picture.bytes / 1024) kB, at its top: \(picture.atTop)")
        ctx.expect(abs(picture.pointSize.width - browser.view.bounds.width) < 1, "the picture is of the whole page view")

        try await ctx.clickRow(d, w, ids["o"])
        _ = try await ctx.readyBrowser(d, w, ids["o"])
        await ctx.sleep(0.5)
        // The page's next load is held 2.5 s, so the picture shows a while.
        _ = try? await URLSession.shared.data(from: try ctx.fixture("/__next", ["path": page.path, "delay": "2500"]))
        ctx.expect(app.runtime.freeHiddenPage(tab), "freed")
        ctx.expectEqual(tab.liveState.comeback?.phase, .waiting, "its picture waits for it")

        let shownAt = ProcessInfo.processInfo.systemUptime
        try await ctx.clickRow(d, w, ids["t"])
        try await ctx.waitUntil("the picture shows", timeout: 2) { tab.liveState.comeback?.phase == .coming }
        ctx.log("\(scheme.rawValue): the picture shows \(Int((ProcessInfo.processInfo.systemUptime - shownAt) * 1000)) ms after the click, decoded in \(String(format: "%.1f", ComebackPictureNSView.lastDecodeMillis)) ms")
        await ctx.sleep(0.6)
        ctx.expectEqual(tab.liveState.comeback?.phase, .coming, "still loading behind it")
        ctx.capture(w, "comeback-picture-sweep-\(scheme.rawValue)")
        await ctx.sleep(0.4)
        ctx.capture(w, "comeback-picture-sweep-later-\(scheme.rawValue)")
        try await ctx.waitUntil("it hands over to the live page", timeout: 15) { tab.liveState.comeback?.phase != .coming }
        let handedOver = ProcessInfo.processInfo.systemUptime - shownAt
        ctx.log("\(scheme.rawValue): handed over \(Int(handedOver * 1000)) ms after the click")
        ctx.expect(handedOver >= 2.4, "not before its held load came in", "\(handedOver) s")
        try await ctx.waitUntil("the picture is gone", timeout: 2) { tab.liveState.comeback == nil }
        liveSince = Date()
        let live = try await ctx.readyBrowser(d, w, ids["t"])
        ctx.expect(!inPlace || live === browser, "freed in place: the same browser")
        try await ctx.waitUntil("the band takes the live page's top again", timeout: 10) { live.state.topEdgeSampled && dark() }
        ctx.expectEqual(band(), bandBefore, "the band's colour is the page's, never the picture's")
        ctx.capture(w, "comeback-live-\(scheme.rawValue)")
      }
      let st = comebacks.stats
      ctx.log(String(format: "captures %d (%d failed): %.0f kB each, %.1f ms asked → kept (max %.1f), %.2f ms on the main thread after the result (max %.2f), %.1f ms decoding off it; pictures held %d kB",
                     st.captures, st.failed, Double(st.bytes) / 1024 / Double(max(1, st.captures)), st.totalMillis / Double(max(1, st.captures)),
                     st.maxTotalMillis, st.mainMillis / Double(max(1, st.captures)), st.maxMainMillis, st.decodeMillis / Double(max(1, st.captures)),
                     comebacks.pictures.totalBytes / 1024))
      ctx.expectEqual(st.handovers, 2, "two comebacks handed over")
    }

    s.test("comeback: a navigation away from the pictured page ends its comeback at once",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let comebacks = app.runtime.comebacks
      let page = try ctx.fixture("/comeback/page.html")
      let ids = try await ctx.workspace(d, "Comeback away", tree: [("t", []), ("o", [])], urls: [page, try ctx.fixture("/nav/b.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ids.ws) }
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: ids["t"]), "tab id")), "page")
      try await ctx.clickRow(d, w, ids["t"])
      _ = try await ctx.readyBrowser(d, w, ids["t"])
      try await ctx.waitUntil("the page's picture is taken", timeout: 10) { comebacks.pictures.picture(for: tab.id)?.isOf(tab.url) == true }
      try await ctx.clickRow(d, w, ids["o"])
      _ = try await ctx.readyBrowser(d, w, ids["o"])
      await ctx.sleep(0.5)
      // Its next load is held 6 s: the comeback would last that long.
      _ = try? await URLSession.shared.data(from: try ctx.fixture("/__next", ["path": page.path, "delay": "6000"]))
      ctx.expect(app.runtime.freeHiddenPage(tab), "freed")
      let handovers = comebacks.stats.handovers
      try await ctx.clickRow(d, w, ids["t"])
      try await ctx.waitUntil("the picture shows", timeout: 2) { tab.liveState.comeback?.phase == .coming }
      let browser = try await { () async throws -> any BrowserHandle in
        try await ctx.waitUntil("its browser", timeout: 3) { app.runtime.browser(for: tab) != nil }
        return try ctx.unwrap(app.runtime.browser(for: tab), "browser")
      }()
      let away = try ctx.fixture("/nav/a.html")
      let leftAt = ProcessInfo.processInfo.systemUptime
      browser.load(away)
      try await ctx.waitUntil("the comeback ends", timeout: 3) { tab.liveState.comeback == nil }
      let took = ProcessInfo.processInfo.systemUptime - leftAt
      ctx.log(String(format: "the picture went %.0f ms after the navigation away (its own load was held 6 s)", took * 1000))
      ctx.expect(tab.url?.path == "/nav/a.html", "on the new page", tab.url?.path ?? "nil")
      ctx.expectEqual(comebacks.stats.handovers, handovers, "ended, not handed over")
      ctx.expect(took < 3, "at once, not at the 10 s limit", "\(took) s")
    }

    s.test("comeback: a scroll that isn't the wheel (a script's, as the scrollbar or the keyboard) gets one picture once it ends",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let comebacks = app.runtime.comebacks
      let ids = try await ctx.workspace(d, "Scroll end", tree: [("t", [])], urls: [try ctx.fixture("/comeback/page.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ids.ws) }
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: ids["t"]), "tab id")), "page")
      try await ctx.clickRow(d, w, ids["t"])
      let browser = try await ctx.readyBrowser(d, w, ids["t"])
      try await ctx.waitUntil("the page's first picture", timeout: 10) { comebacks.pictures.picture(for: tab.id)?.isOf(tab.url) == true }
      await ctx.sleep(3.5)
      let before = comebacks.stats.captures, settles = browser.state.scrollSettles
      _ = try await browser.evaluateJavaScript("window.scrollBy(0, 400); 1")
      try await ctx.waitUntil("the page reports the scroll ended", timeout: 3) { browser.state.scrollSettles > settles }
      try await ctx.waitUntil("one picture once it ended", timeout: 5) { comebacks.stats.captures == before + 1 }
      await ctx.sleep(3)
      ctx.expectEqual(comebacks.stats.captures, before + 1, "one picture for one scroll")
      ctx.expectEqual(comebacks.pictures.picture(for: tab.id)?.atTop, false, "taken scrolled down")
    }

    s.test("comeback: on an animated page, one picture per settle and none while it sits still; frames with pictures on against off",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let comebacks = app.runtime.comebacks
      ctx.onCleanup { comebacks.isEnabled = true }
      let ids = try await ctx.workspace(d, "Animated", tree: [("t", [])], urls: [try ctx.fixture("/comeback/animated.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ids.ws) }
      try await ctx.clickRow(d, w, ids["t"])
      let browser = try await ctx.readyBrowser(d, w, ids["t"])
      let frame = browser.view.convert(browser.view.bounds, to: nil)
      let middle = NSPoint(x: frame.midX, y: frame.midY)
      await ctx.sleep(2.5)  // its first picture (shown, no picture yet) is taken
      struct Frames: Decodable { var frames: Int; var usual: Double; var long: Int; var dropped: Int; var worst: Double }
      @MainActor func frames(_ window: Double, scroll: Bool) async throws -> (Frames, captures: Int) {
        let before = comebacks.stats.captures
        _ = try await browser.evaluateJavaScript("window.__markFrames()")
        if scroll { await E2EInput.smoothScroll(dy: -240, at: middle, in: w, duration: 0.5) }
        await ctx.sleep(window)
        let json = try ctx.unwrap(try await browser.evaluateJavaScript("window.__frameStats()"), "frame stats")
        let text = try ctx.unwrap(try JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed) as? String, "stats text")
        return (try JSONDecoder().decode(Frames.self, from: Data(text.utf8)), comebacks.stats.captures - before)
      }
      @MainActor func line(_ name: String, _ r: (Frames, captures: Int)) -> String {
        "\(name): \(r.0.frames) frames (usual \(r.0.usual) ms), \(r.0.long) long, \(r.0.dropped) dropped, worst \(r.0.worst) ms, \(r.captures) picture(s)"
      }
      // Sitting still while it animates: no picture.
      let still = try await frames(8, scroll: false)
      ctx.log(line("sitting still, pictures on", still))
      ctx.expectEqual(still.captures, 0, "no picture while it sits still, however it animates")
      // A scroll, then 4 s: pictures off, then on (one per settle).
      var off: [(Frames, captures: Int)] = [], on: [(Frames, captures: Int)] = []
      for round in 0..<3 {
        comebacks.isEnabled = false
        off.append(try await frames(4, scroll: true))
        ctx.log(line("round \(round + 1), a scroll, pictures off", off.last!))
        comebacks.isEnabled = true
        on.append(try await frames(4, scroll: true))
        ctx.log(line("round \(round + 1), a scroll, pictures on", on.last!))
      }
      ctx.expect(off.allSatisfy { $0.captures == 0 }, "off: no picture")
      ctx.expect(on.allSatisfy { $0.captures == 1 }, "on: one picture per scroll that settled", on.map { "\($0.captures)" }.joined(separator: ", "))
      let droppedOff = off.reduce(0) { $0 + $1.0.dropped }, droppedOn = on.reduce(0) { $0 + $1.0.dropped }
      let framesOff = off.reduce(0) { $0 + $1.0.frames }, framesOn = on.reduce(0) { $0 + $1.0.frames }
      ctx.log("frames dropped over 3 scrolls: \(droppedOff) of \(framesOff) with pictures off, \(droppedOn) of \(framesOn) with pictures on (3 pictures)")
      ctx.expect(droppedOn <= droppedOff + 3, "at most a frame per picture more than with pictures off", "\(droppedOn) vs \(droppedOff)")
    }

    s.test("comeback: a playing video gets no picture, whatever happens on its page",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let comebacks = app.runtime.comebacks
      let ids = try await ctx.workspace(d, "Video", tree: [("t", [])], urls: [try ctx.fixture("/media/video.html", ["src": "webm"])])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ids.ws) }
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: ids["t"]), "tab id")), "page")
      let before = comebacks.stats.captures, heldBefore = comebacks.stats.heldBack
      try await ctx.clickRow(d, w, ids["t"])
      let browser = try await ctx.readyBrowser(d, w, ids["t"])
      try await ctx.waitUntil("the video plays", timeout: 10) { tab.liveState.hasVideo }
      let frame = browser.view.convert(browser.view.bounds, to: nil)
      for _ in 0..<3 {
        await E2EInput.smoothScroll(dy: -120, at: NSPoint(x: frame.midX, y: frame.midY), in: w, duration: 0.4)
        await ctx.sleep(3)
      }
      ctx.expect(tab.liveState.hasVideo, "still playing")
      ctx.expectEqual(comebacks.stats.captures - before, 0, "no picture while the video plays")
      ctx.log("checks held back while playing: \(comebacks.stats.heldBack - heldBefore)")
      ctx.expect(comebacks.stats.heldBack > heldBefore, "its changes were seen and held back")
    }

    s.test("comeback: what a picture costs: time, the main thread's longest stall, size; against idle and against the colour sampler's kind of capture",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let comebacks = app.runtime.comebacks
      comebacks.isEnabled = false  // only this test's captures
      ctx.onCleanup { comebacks.isEnabled = true }
      let ids = try await ctx.workspace(d, "Picture cost", tree: [("t", [])], urls: [try ctx.fixture("/comeback/page.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ids.ws) }
      try await ctx.clickRow(d, w, ids["t"])
      let browser = try await ctx.readyBrowser(d, w, ids["t"])
      let capturer = try ctx.unwrap(browser as? PagePictureCapturing, "engine takes pictures")
      await ctx.sleep(2)
      /// The main thread's longest gap between 2 ms timer fires while `work` runs (one capture), in ms.
      @MainActor final class Probe { var last = 0.0, worst = 0.0 }
      @MainActor func stall(_ work: @MainActor () async -> Void) async -> Double {
        let probe = Probe()
        probe.last = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 0.002, repeats: true) { _ in
          MainActor.assumeIsolated {
            let now = ProcessInfo.processInfo.systemUptime
            probe.worst = max(probe.worst, now - probe.last)
            probe.last = now
          }
        }
        RunLoop.main.add(timer, forMode: .common)
        await work()
        await ctx.sleep(0.15)  // the result's tail on the main thread
        timer.invalidate()
        return probe.worst * 1000
      }
      let avg = { (a: [Double]) in a.isEmpty ? 0 : a.reduce(0, +) / Double(a.count) }
      var idle: [Double] = [], jpeg: [Double] = [], png: [Double] = [], totals: [Double] = [], bytes: [Int] = []
      for _ in 0..<6 {
        idle.append(await stall { await ctx.sleep(0.3) })
        await ctx.sleep(0.3)
        jpeg.append(await stall {
          if let c = await capturer.capturePicture(quality: comebacks.timing.quality, timeout: 3).capture {
            totals.append(c.totalMillis); bytes.append(c.jpeg.count)
          }
        })
        await ctx.sleep(0.3)
        png.append(await stall {
          _ = await DewEngineBootstrap.devTools(browser, method: "Page.captureScreenshot",
                                                  params: #"{"format":"png","optimizeForSpeed":true,"fromSurface":true}"#)
        })
        await ctx.sleep(0.3)
      }
      let f = { (a: [Double]) in a.map { String(format: "%.0f", $0) }.joined(separator: " ") }
      ctx.log(String(format: "a picture: %.0f ms asked → here, %.0f kB, %d px wide", avg(totals), Double(bytes.reduce(0, +)) / 1024 / Double(max(1, bytes.count)),
                     Int(browser.view.bounds.width * (w.backingScaleFactor))))
      ctx.log("main thread's longest stall (ms) idle: \(f(idle)); a picture (JPEG): \(f(jpeg)); a colour sampler capture (PNG, fast): \(f(png))")
      ctx.log(String(format: "averages: idle %.1f, picture %.1f, sampler capture %.1f ms; pictures held %d kB", avg(idle), avg(jpeg), avg(png),
                     comebacks.pictures.totalBytes / 1024))
      ctx.expect(totals.count == 6, "pictures taken", "\(totals.count)")
      // Chromium encodes a screenshot on its UI thread (the app's main thread); a picture must cost no more than the
      // colour sampler's own captures do.
      ctx.expect(avg(jpeg) <= avg(png) + 5, "a picture stalls the main thread no longer than a colour sampler capture",
                 String(format: "%.1f vs %.1f ms", avg(jpeg), avg(png)))
    }
  }
}
