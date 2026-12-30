#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import Observation

/// Frame-by-frame film of workspace swipes (single swipes and quick chains, in Magic, Light and Dark): measures when
/// the destination page's first frame shows, the longest gap between frames just before it, whether the page area ever
/// sits dark/blank before showing, and whether the toolbar band, toolbar title, sidebar controls and appearance change
/// in the same frame as the page.
extension UISuites {
  func addSwipeLandingFilmTests(_ s: E2ESuite) {
    s.test("swipe landing: film of a swipe shows the page on time with no stall and changes chrome in the same frame",
           timeout: 360, requires: [.shellDriver, .fixtures, .foreground, .realEngine]) { ctx in
      guard E2EWindowStream.isAvailable else { try ctx.skip("no Screen Recording: the swipe film can't be recorded") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      let originalScheme = app.colorScheme
      ctx.onCleanup { app.colorScheme = originalScheme }

      // Add three shared favorites so Favorites, PreviewFavorites, Emboss and KeyEdge are active during swipes.
      let favoritesBefore = Set(app.library.allFavorites.map(\.id))
      ctx.onCleanup { UISuites.removeFavorites(app, except: favoritesBefore) }
      for path in ["/theme/green.html", "/theme/blue.html", "/theme/red.html"] where app.actions.favoritePlacesLeft >= 1 {
        _ = app.actions.addFavorite(url: try ctx.fixture(path), open: false)
      }

      // Four workspaces with visually distinct pages, bands and light/dark palettes: Cream (light), Night (dark),
      // Green (colored band + light body), Blue (colored band + light body).
      @MainActor func makeWS(_ name: String, _ path: String, _ tag: String, pins: Int) async throws -> Workspace {
        let urls = [
          try ctx.fixture(path),
          try ctx.fixture("/tab", ["n": "\(tag)2"]),
          try ctx.fixture("/tab", ["n": "\(tag)3"]),
          try ctx.fixture("/tab", ["n": "\(tag)4"]),
        ]
        let tree = try await ctx.workspace(d, name, tree: (1...4).map { ("\(tag)\($0)", []) }, urls: urls)
        let ws = try ctx.unwrap(app.library.workspace(withID: UUID(uuidString: tree.ws)!), "workspace \(name)")
        await d.e2eSelectWorkspace(id: tree.ws)
        for i in 1...pins {
          if let tab = UUID(uuidString: tree.order[i]).flatMap(app.findTab) {
            app.actions.togglePin(tab, notify: false)
          }
        }
        if let front = UUID(uuidString: tree.order[0]).flatMap(app.findTab) {
          app.actions.goToTab(front)
        }
        return ws
      }

      let cream = try await makeWS("Film Cream", "/theme/cream.html", "fc", pins: 2)
      let night = try await makeWS("Film Night", "/theme/night.html", "fn", pins: 1)
      let green = try await makeWS("Film Green", "/theme/green.html", "fg", pins: 2)
      let blue = try await makeWS("Film Blue", "/theme/blue.html", "fb", pins: 1)
      let spaces = [cream, night, green, blue]

      // Visit every workspace once so all four pages are warm and painted before filming.
      for ws in spaces {
        app.actions.goToWorkspace(ws)
        try await ctx.waitUntil("loaded \(ws.displayTitle)", timeout: 10) {
          app.currentWorkspace === ws && app.displayedPrimaryTab === ws.primaryTab
            && ws.primaryTab?.liveState.hasBrowser == true && ws.primaryTab?.liveState.displaysLoading == false
        }
        await ctx.sleep(0.35)
      }

      let container = try ctx.unwrap(app.mainBrowserContainer, "main browser container")
      let sidebarFrame = try ctx.unwrap(E2EViewFrames.frame("sidebar", in: w), "sidebar frame")
      let shotRect = NSRect(origin: .zero, size: w.frame.size)

      // Locate regions in window coordinates.
      let pageInWindow = container.convert(container.bounds, to: nil)
      let pageTopRect = NSRect(x: pageInWindow.minX + pageInWindow.width * 0.25,
                               y: pageInWindow.maxY - 90,
                               width: pageInWindow.width * 0.5, height: 60)
      let pageMidRect = NSRect(x: pageInWindow.midX - 60, y: pageInWindow.midY - 60, width: 120, height: 120)
      let bandView = w.contentView.flatMap { Self.firstSubview(of: $0, as: ToolbarBandFillView.self) }
      let bandInWindow = bandView.map { $0.convert($0.bounds, to: nil) }
        ?? NSRect(x: pageInWindow.minX, y: pageInWindow.maxY, width: pageInWindow.width, height: 34)
      let bandSampleRect = NSRect(x: bandInWindow.minX + bandInWindow.width * 0.18,
                                  y: bandInWindow.minY + 6,
                                  width: max(20, bandInWindow.width * 0.14),
                                  height: max(10, bandInWindow.height - 12))
      let titleSampleRect = NSRect(x: bandInWindow.midX - 90, y: bandInWindow.minY + 4,
                                   width: 180, height: max(12, bandInWindow.height - 8))
      let sidebarTopRect = NSRect(x: sidebarFrame.minX + 8, y: sidebarFrame.maxY - 34,
                                  width: max(40, sidebarFrame.width - 16), height: 26)
      let sidebarBottomRect = NSRect(x: sidebarFrame.minX + 8, y: sidebarFrame.minY + 6,
                                     width: max(40, sidebarFrame.width - 16), height: 28)

      @MainActor func hoverOffSidebar() async {
        let content = w.contentView?.bounds ?? shotRect
        await E2EInput.hover(to: NSPoint(x: content.maxX - 60, y: content.midY), in: w)
      }

      /// Captures a single swipe (or quick chain) at 120 Hz via ScreenCaptureKit, measuring page arrival, max frame gap
      /// around landing, dark/blank page frames, chrome sync, and SwitchCost.
      /// `hiddenFor`: seconds on `startWS` before the swipe, the destination hidden all the while.
      @MainActor func filmCase(_ name: String, from startWS: Workspace, to targetWS: Workspace, steps: Int,
                               direction: CGFloat = -1, hiddenFor: TimeInterval = 0) async throws -> [String: Any] {
        app.actions.goToWorkspace(startWS)
        try await ctx.waitUntil("\(name): settled on \(startWS.displayTitle)", timeout: 5) {
          app.currentWorkspace === startWS && app.displayedPrimaryTab === startWS.primaryTab
            && !row.swipe.isActive && row.swipe.view?.isCovered != true
            && row.swipe.view?.previewsSettledForTesting == true
        }
        await hoverOffSidebar()
        await ctx.sleep(0.45 + hiddenFor)

        let stream = try await E2EWindowStream.start(w, maxFrames: 360)
        ctx.onCleanup { _ = await stream.stop() }
        try await ctx.waitUntil("\(name): first stream frame", timeout: 3) { stream.frameCount > 0 }
        await ctx.sleep(0.1)

        // Record the exact uptime when app.currentWorkspace or presentationHold writes (onChange fires synchronously
        // at willSet inside goToWorkspace / releasePresentation).
        let marks = SwipeFilmMarks()
        marks.watch(app: app, target: targetWS, waitRelease: steps > 1)

        SwitchCost.reset()
        // Drive 1 swipe or a quick N-swipe chain using real spring settling (ended: true, no artificial complete: true).
        for k in 0..<steps {
          let token = try ctx.unwrap(row.debugBeginSwipe(), "\(name): swipe \(k + 1) began")
          for step in 1...10 {
            row.debugSwipe(token, amount: direction * 0.06 * CGFloat(step))
            await ctx.sleep(0.016)
          }
          if k == steps - 1 { marks.liftedAt = ProcessInfo.processInfo.systemUptime }
          row.debugSwipe(token, amount: direction * 0.65, ended: true)
          if k < steps - 1 {
            // Catch while still settling, just like a quick chain of swipes.
            await ctx.sleep(0.048)
          }
        }

        try await ctx.waitUntil("\(name): landed on \(targetWS.displayTitle)", timeout: 5) {
          app.currentWorkspace === targetWS && app.displayedPrimaryTab === targetWS.primaryTab
            && app.presentationHold == nil && !row.swipe.isActive && row.swipe.view?.isCovered != true
        }
        await ctx.sleep(0.45)
        let frames = await stream.stop().filter { $0.contentScale == 1 }

        let tRef = (steps > 1 ? (marks.releasedAt ?? marks.switchedAt) : marks.switchedAt) ?? marks.liftedAt ?? 0
        guard frames.count >= 10 else {
          ctx.expect(false, "\(name): enough frames captured", "\(frames.count) frames")
          return ["name": name, "frames": frames.count]
        }

        let samples: [SwipeRegionSample] = frames.compactMap { f in
          guard let pt = E2EScreenSampler.mean(of: f.image, part: pageTopRect, of: shotRect, at: f.time),
                let pm = E2EScreenSampler.mean(of: f.image, part: pageMidRect, of: shotRect, at: f.time),
                let bd = E2EScreenSampler.mean(of: f.image, part: bandSampleRect, of: shotRect, at: f.time),
                let st = E2EScreenSampler.mean(of: f.image, part: sidebarTopRect, of: shotRect, at: f.time),
                let sb = E2EScreenSampler.mean(of: f.image, part: sidebarBottomRect, of: shotRect, at: f.time) else { return nil }
          let titleCrop = E2EScreenSampler.crop(f.image, part: titleSampleRect, of: shotRect)
          let tt = titleCrop.flatMap { E2EScreenSampler.thumbnail(of: $0) }
          return SwipeRegionSample(time: f.time, image: f.image, pageTop: pt, pageMid: pm, band: bd, titleThumb: tt,
                                   sidebarTop: st, sidebarBottom: sb)
        }
        guard let beforeS = samples.last(where: { $0.time < tRef - 0.02 }) ?? samples.first,
              let afterS = samples.last else {
          return ["name": name, "frames": samples.count]
        }

        // First frame (from tRef - 0.015 onward) where each region matches settled look (within 35% of total delta).
        func firstMatchIndex(_ extract: (SwipeRegionSample) -> E2EScreenSampler.Sample) -> Int? {
          let a = extract(beforeS), b = extract(afterS)
          let full = b.distance(to: a)
          guard full >= 8 else { return nil }
          return samples.indices.first { i in
            samples[i].time >= tRef - 0.015 && extract(samples[i]).distance(to: b) <= max(6, full * 0.35)
          }
        }
        // First frame where a region visibly departs from beforeS (used on chains where the cover fades over 120 ms).
        func firstDepartIndex(_ extract: (SwipeRegionSample) -> E2EScreenSampler.Sample) -> Int? {
          let a = extract(beforeS), b = extract(afterS)
          let full = b.distance(to: a)
          guard full >= 8 else { return nil }
          return samples.indices.first { i in
            samples[i].time >= tRef - 0.015 && extract(samples[i]).distance(to: a) >= min(10, full * 0.12)
          }
        }
        let usePageTop = afterS.pageTop.distance(to: beforeS.pageTop) >= afterS.pageMid.distance(to: beforeS.pageMid)
        let pageIdx: Int? = usePageTop ? firstMatchIndex(\.pageTop) : firstMatchIndex(\.pageMid)
        let pageStartIdx: Int? = usePageTop ? firstDepartIndex(\.pageTop) : firstDepartIndex(\.pageMid)
        let bandIdx = firstMatchIndex(\.band)
        let sidebarTopIdx = firstMatchIndex(\.sidebarTop)
        let sidebarBottomIdx = firstMatchIndex(\.sidebarBottom)
        let titleIdx: Int? = {
          guard let full = E2EScreenSampler.changedFraction(beforeS.titleThumb, afterS.titleThumb, threshold: 18),
                full >= 0.01 else { return nil }
          return samples.indices.first { i in
            samples[i].time >= tRef - 0.015
              && (E2EScreenSampler.changedFraction(samples[i].titleThumb, afterS.titleThumb, threshold: 18) ?? 1) <= full * 0.35
          }
        }()

        // Longest gap between consecutive frames in the window around landing (from tRef - 0.06 through pageIdx).
        // On a chain, `chainSettle` deliberately holds the window static for 100 ms before `tRef` (no SCStream frames
        // while static); `activeGapMs` measures consecutive frame gaps during active animation (excluding that static
        // hold) and between frames after `tRef`.
        var maxGapMs: Double = 0
        var maxGapAtMs: Double = 0
        var activeGapMs: Double = 0
        var darkBeforePage = 0
        let windowEndIdx = pageIdx ?? (samples.count - 1)
        for i in 1...windowEndIdx {
          guard samples[i].time >= tRef - 0.06 else { continue }
          let gapMs = (samples[i].time - samples[i - 1].time) * 1000
          if gapMs > maxGapMs {
            maxGapMs = gapMs
            maxGapAtMs = (samples[i].time - tRef) * 1000
          }
          if steps == 1 {
            activeGapMs = max(activeGapMs, gapMs)
          } else if samples[i - 1].time >= tRef {
            activeGapMs = max(activeGapMs, gapMs)
          }
        }
        // Check for frames between tRef and pageIdx where page area sits dark/blank (far from both start and target).
        if let pageIdx {
          for i in 0..<pageIdx where samples[i].time >= tRef {
            let pm = samples[i].pageMid
            let nearBefore = pm.distance(to: beforeS.pageMid) < 25
            let nearAfter = pm.distance(to: afterS.pageMid) < 25
            if !nearBefore && !nearAfter && max(pm.r, pm.g, pm.b) < 70 {
              darkBeforePage += 1
            }
          }
        }

        // The longest gap between frames over the spring's first 200 ms after the fingers lift, where a swipe's work at
        // the lift lands (logged, not checked).
        var liftGapMs: Double = 0
        if let lifted = marks.liftedAt {
          for i in samples.indices.dropFirst() where samples[i].time > lifted && samples[i - 1].time < lifted + 0.2 {
            liftGapMs = max(liftGapMs, (samples[i].time - samples[i - 1].time) * 1000)
          }
        }

        let pageFirstMs = pageIdx.map { (samples[$0].time - tRef) * 1000 } ?? -1
        let pageStartMs = pageStartIdx.map { (samples[$0].time - tRef) * 1000 } ?? -1
        let bandFirstMs = bandIdx.map { (samples[$0].time - tRef) * 1000 }
        let titleFirstMs = titleIdx.map { (samples[$0].time - tRef) * 1000 }
        let sTopFirstMs = sidebarTopIdx.map { (samples[$0].time - tRef) * 1000 }
        let sBotFirstMs = sidebarBottomIdx.map { (samples[$0].time - tRef) * 1000 }

        // Frame index deltas vs page first frame (0 = exact same frame!). Use `pageStartIdx` so a 120 ms chain reveal
        // fade (or a single 120 Hz scanout frame) compares chrome against the exact frame the page transition begins.
        let refPageIdx = pageStartIdx ?? pageIdx
        let chromeIndices: [(String, Int?)] = [
          ("band", bandIdx), ("title", titleIdx), ("sidebarTop", sidebarTopIdx), ("sidebarBottom", sidebarBottomIdx),
        ]
        var desyncs: [String] = []
        if let pIdx = refPageIdx {
          for (label, idx) in chromeIndices {
            guard let idx, idx != pIdx else { continue }
            let dMs = (samples[idx].time - samples[pIdx].time) * 1000
            desyncs.append("\(label): \(idx - pIdx)f (\(String(format: "%+.0f", dMs)) ms)")
          }
        }
        // A single swipe's page area goes from the leaving page to the arriving one in one frame: a frame in between
        // (blank, as a page that hasn't drawn since it was shown) is attached.
        if steps == 1, let pIdx = pageIdx, let sIdx = pageStartIdx, pIdx - sIdx > 0 {
          desyncs.append("pageSettle: +\(pIdx - sIdx)f")
          if let png = E2ECapture.pngData(samples[sIdx].image) {
            ctx.attach(png, name: "\(name)-between.png", allowedWhenPrivate: true)
          }
        }

        // Top SwitchCost breakdown + lastTurnLine.
        let topCosts = SwitchCost.stats.sorted { $0.value.ms > $1.value.ms }.prefix(14)
          .map { "\($0.key)=\(String(format: "%.1f", $0.value.ms))ms(n=\($0.value.count))" }
          .joined(separator: ", ")
        let turnLine = SwitchCost.lastTurnLine ?? "-"
        let commitMs = marks.commitAfterRefAt.map { ($0 - tRef) * 1000 } ?? -1

        ctx.log("\(name): frames=\(samples.count) pageFirst=\(String(format: "%.1f", pageFirstMs))ms " +
                "pageStart=\(String(format: "%.1f", pageStartMs))ms commit=\(String(format: "%.1f", commitMs))ms " +
                "maxGap=\(String(format: "%.1f", maxGapMs))ms(@\(String(format: "%+.0f", maxGapAtMs))ms) " +
                "activeGap=\(String(format: "%.1f", activeGapMs))ms " +
                "liftGap=\(String(format: "%.1f", liftGapMs))ms " +
                "darkBefore=\(darkBeforePage) " +
                "band=\(bandFirstMs.map { String(format: "%.1f", $0) } ?? "-")ms " +
                "title=\(titleFirstMs.map { String(format: "%.1f", $0) } ?? "-")ms " +
                "sbTop=\(sTopFirstMs.map { String(format: "%.1f", $0) } ?? "-")ms " +
                "sbBot=\(sBotFirstMs.map { String(format: "%.1f", $0) } ?? "-")ms " +
                "desync=[\(desyncs.joined(separator: "; "))] | costs: \(topCosts) | turn: \(turnLine)")

        // Log the individual frames around landing for full diagnostic visibility.
        let around = samples.indices.filter { samples[$0].time >= tRef - 0.05 && samples[$0].time <= tRef + 0.18 }
        let timeline = around.map { i -> String in
          let dt = i > 0 ? (samples[i].time - samples[i - 1].time) * 1000 : 0
          let pFlag = pageIdx == i ? "P" : (pageStartIdx == i ? "p" : "")
          let bFlag = bandIdx == i ? "B" : ""
          let tFlag = titleIdx == i ? "T" : ""
          let sFlag = (sidebarTopIdx == i || sidebarBottomIdx == i) ? "S" : ""
          let flags = pFlag + bFlag + tFlag + sFlag
          let suffix = flags.isEmpty ? "" : ":\(flags)"
          return String(format: "%+.0fms(dt=%.0f", (samples[i].time - tRef) * 1000, dt) + "\(suffix))"
        }.joined(separator: " ")
        ctx.log("  timeline: \(timeline)")

        ctx.metric("swipefilm.\(name).page_first_ms", pageFirstMs)
        ctx.metric("swipefilm.\(name).page_start_ms", pageStartMs)
        ctx.metric("swipefilm.\(name).commit_ms", commitMs)
        ctx.metric("swipefilm.\(name).max_gap_ms", maxGapMs)
        ctx.metric("swipefilm.\(name).active_gap_ms", activeGapMs)
        ctx.metric("swipefilm.\(name).lift_gap_ms", liftGapMs)
        ctx.metric("swipefilm.\(name).dark_before_page", Double(darkBeforePage), unit: "count")
        ctx.metric("swipefilm.\(name).desync_count", Double(desyncs.count), unit: "count")

        ctx.expect(pageIdx != nil, "\(name): destination page appeared in the film")
        // The two caps on main-thread time hold in an optimized build only: a Debug build's turns run slower, so there
        // they're logged. The chain's cap is the turn that reveals the landed workspace, at a glance (an M1 Mac mini
        // measures 60-71 ms for a Magic chain that changes the window's appearance, 12-23 ms for Light and Dark); what a
        // person sees, the frames, is checked in every build below.
        let gapNote = String(format: "active gap %.1f ms (raw %.1f ms)", activeGapMs, maxGapMs)
        let commitNote = String(format: "commit %.1f ms (pageStart %.1f ms)", commitMs, pageStartMs)
        #if DEBUG
        ctx.log("\(name): Debug build, timing logged, not checked: \(gapNote); \(commitNote)")
        #else
        ctx.expect(activeGapMs <= 35, "\(name): no stall before the page shows", gapNote)
        if steps > 1 {
          ctx.expect(commitMs >= 0 && commitMs <= 80, "\(name): chain reveal commits promptly after release", commitNote)
        }
        #endif
        ctx.expect(darkBeforePage == 0, "\(name): page area never sits dark before showing", "\(darkBeforePage) dark frames")
        ctx.expect(desyncs.isEmpty, "\(name): toolbar band, title and sidebar controls change in the same frame as the page",
                   desyncs.joined(separator: "; "))

        return [
          "name": name,
          "frames": samples.count,
          "page_first_ms": pageFirstMs,
          "page_start_ms": pageStartMs,
          "commit_ms": commitMs,
          "max_gap_ms": maxGapMs,
          "active_gap_ms": activeGapMs,
          "lift_gap_ms": liftGapMs,
          "max_gap_at_ms": maxGapAtMs,
          "dark_before_page": darkBeforePage,
          "desync": desyncs,
          "costs": topCosts,
          "turn": turnLine,
        ]
      }

      var report: [[String: Any]] = []
      for (schemeName, setting) in [("magic", ColorSchemeSetting.magic), ("light", .light), ("dark", .dark)] {
        app.colorScheme = setting
        app.updatePalette()
        await ctx.sleep(0.4)
        report.append(try await filmCase("\(schemeName)_cream_to_night", from: cream, to: night, steps: 1))
        report.append(try await filmCase("\(schemeName)_night_to_green", from: night, to: green, steps: 1))
        report.append(try await filmCase("\(schemeName)_green_to_blue", from: green, to: blue, steps: 1))
        report.append(try await filmCase("\(schemeName)_chain3_cream_to_blue", from: cream, to: blue, steps: 3))
      }
      // Back to a page hidden long enough that the engine has dropped its picture: hidden pages' pictures are dropped
      // on a 10 s timer once hidden more than 10 s, so only past 20 s is that sure.
      report.append(try await filmCase("dark_blue_back_to_green_hidden21s", from: blue, to: green, steps: 1, direction: 1,
                                       hiddenFor: 21))
      ctx.attachJSON(report, name: "swipe-landing-film.json", allowedWhenPrivate: true)
    }

    // A click while a swipe's spring settles lands the swipe at once and shows the arriving page in the click's turn.
    // The window's layout pass in that same turn showed the page the card had stored, the one left (already emptied),
    // until the card's update a few frames later brought the arriving page back, out of the window meanwhile: it came
    // back blank and drew again. Filmed onto pages hidden past 20 s (their pictures dropped, as in the film above).
    s.test("swipe landing: a click on the page while the spring settles shows the arriving page with no blank frame",
           timeout: 240, requires: [.shellDriver, .fixtures, .foreground, .realEngine]) { ctx in
      guard E2EWindowStream.isAvailable else { try ctx.skip("no Screen Recording: the swipe film can't be recorded") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      var spaces: [Workspace] = []
      for (i, path) in ["/theme/blue.html", "/theme/green.html"].enumerated() {
        let name = "Spring Click \(i + 1)"
        let tree = try await ctx.workspace(d, name, tree: [(name, [])], urls: [try ctx.fixture(path)])
        let ws = try ctx.unwrap(app.library.workspace(withID: UUID(uuidString: tree.ws)!), name)
        await d.e2eSelectWorkspace(id: tree.ws)
        let front = try ctx.unwrap(tree.order.first.flatMap(UUID.init(uuidString:)).flatMap(app.findTab), "\(name) page")
        app.actions.goToTab(front)
        _ = try await ctx.readyBrowser(d, w, front.id.uuidString, fixtureReady: false)
        await ctx.sleep(0.6)
        spaces.append(ws)
      }
      let list = app.library.visibleWorkspacesInThisWindow
      guard let first = list.firstIndex(of: spaces[0]), list.indices.contains(first + 1), list[first + 1] === spaces[1] else {
        try ctx.skip("the two workspaces aren't side by side")
      }
      let container = try ctx.unwrap(app.mainBrowserContainer, "main browser container")
      let pageRect = container.convert(container.bounds.insetBy(dx: 12, dy: 12), to: nil)
      let shotRect = NSRect(origin: .zero, size: w.frame.size)
      let content = w.contentView?.bounds ?? shotRect

      // Forth onto the green page, then back onto the blue one: each hidden 21 s before its swipe.
      for (k, (from, to, direction)) in [(spaces[0], spaces[1], CGFloat(-1)), (spaces[1], spaces[0], CGFloat(1))].enumerated() {
        let name = "click in spring \(k + 1)"
        app.pickWorkspace(from)
        try await ctx.waitUntil("\(name): settled on \(from.displayTitle)", timeout: 8) {
          app.currentWorkspace === from && app.displayedPrimaryTab === from.primaryTab && app.presentationHold == nil
            && !row.swipe.isActive && row.swipe.view?.isCovered != true && row.swipe.view?.previewsSettledForTesting == true
        }
        await E2EInput.hover(to: NSPoint(x: content.maxX - 60, y: content.midY), in: w)
        await ctx.sleep(21)
        let stream = try await E2EWindowStream.start(w, maxFrames: 400)
        ctx.onCleanup { _ = await stream.stop() }
        try await ctx.waitUntil("\(name): first stream frame", timeout: 3) { stream.frameCount > 0 }
        await ctx.sleep(0.1)
        let token = try ctx.unwrap(row.debugBeginSwipe(), "\(name): swipe began")
        for step in 1...10 {
          row.debugSwipe(token, amount: direction * 0.06 * CGFloat(step))
          await ctx.sleep(0.016)
        }
        row.debugSwipe(token, amount: direction * 0.65, ended: true)
        await ctx.sleep(0.12)
        ctx.expect(row.swipe.isActive, "\(name): the spring is still settling at the click")
        let clickedAt = ProcessInfo.processInfo.systemUptime
        await E2EInput.click(at: NSPoint(x: pageRect.midX, y: pageRect.midY), in: w)
        try await ctx.waitUntil("\(name): landed on \(to.displayTitle)", timeout: 8) {
          app.currentWorkspace === to && app.displayedPrimaryTab === to.primaryTab && app.presentationHold == nil
            && !row.swipe.isActive && row.swipe.view?.isCovered != true
        }
        await ctx.sleep(0.4)
        let frames = await stream.stop().filter { $0.contentScale == 1 }
        guard frames.count >= 10 else {
          ctx.expect(false, "\(name): enough frames captured", "\(frames.count) frames")
          continue
        }
        // A blank page: a frame after the click whose page area is like neither the page before the swipe (the first
        // frame) nor the page landed on (the last).
        let thumbs = frames.map { f in
          E2EScreenSampler.crop(f.image, part: pageRect, of: shotRect).flatMap { E2EScreenSampler.thumbnail(of: $0) }
        }
        let blank = frames.indices.filter { i in
          frames[i].time >= clickedAt && (E2EScreenSampler.changedFraction(thumbs[i], thumbs.first ?? nil) ?? 1) > 0.12
            && (E2EScreenSampler.changedFraction(thumbs[i], thumbs.last ?? nil) ?? 1) > 0.12
        }
        let at = blank.map { String(format: "%+.0f", (frames[$0].time - clickedAt) * 1000) }
        ctx.log("\(name): \(frames.count) frames, blank frames after the click at [\(at.joined(separator: ", "))] ms")
        if let i = blank.first, let png = E2ECapture.pngData(frames[i].image) {
          ctx.attach(png, name: "click-in-spring-\(k + 1)-blank.png", allowedWhenPrivate: true)
        }
        ctx.expect(blank.isEmpty, "\(name): the page area goes from the swipe to the arriving page with no blank frame",
                   "\(blank.count) blank frames at [\(at.joined(separator: ", "))] ms after the click")
      }
    }
  }

  @MainActor
  private static func firstSubview<T: NSView>(of root: NSView, as type: T.Type) -> T? {
    if let match = root as? T { return match }
    for sub in root.subviews {
      if let match = firstSubview(of: sub, as: type) { return match }
    }
    return nil
  }
}

@MainActor
private final class SwipeFilmMarks {
  var liftedAt: TimeInterval?
  var lastWorkspaceChangeAt: TimeInterval?
  var lastHoldChangeAt: TimeInterval?
  var switchedAt: TimeInterval?
  var releasedAt: TimeInterval?
  var commitAfterRefAt: TimeInterval?

  private func recordNextCommit() {
    guard commitAfterRefAt == nil else { return }
    let obs = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, 2_000_002) { [weak self] _, _ in
      MainActor.assumeIsolated {
        if self?.commitAfterRefAt == nil { self?.commitAfterRefAt = ProcessInfo.processInfo.systemUptime }
      }
    }
    if let obs { CFRunLoopAddObserver(CFRunLoopGetMain(), obs, .commonModes) }
  }

  func watch(app: AppState, target: Workspace, waitRelease: Bool) {
    let wasTarget = app.currentWorkspace === target
    let hadHold = app.presentationHold != nil
    withObservationTracking {
      _ = app.currentWorkspace?.id
      _ = app.presentationHold?.generation
    } onChange: { [weak self, weak app, weak target] in
      MainActor.assumeIsolated {
        guard let self, let app, let target else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if !wasTarget { self.lastWorkspaceChangeAt = now }
        if hadHold { self.lastHoldChangeAt = now }
        RunLoop.main.perform(inModes: [.common]) { [weak self, weak app, weak target] in
          MainActor.assumeIsolated {
            guard let self, let app, let target else { return }
            if app.currentWorkspace === target, self.switchedAt == nil {
              self.switchedAt = self.lastWorkspaceChangeAt ?? now
              if !waitRelease { self.recordNextCommit() }
            }
            if self.switchedAt != nil, app.presentationHold == nil, self.releasedAt == nil {
              self.releasedAt = self.lastHoldChangeAt ?? self.switchedAt ?? now
              if waitRelease { self.recordNextCommit() }
            }
            if self.switchedAt == nil || (waitRelease && self.releasedAt == nil) {
              self.watch(app: app, target: target, waitRelease: waitRelease)
            }
          }
        }
      }
    }
  }
}

private struct SwipeRegionSample {
  let time: TimeInterval
  let image: CGImage
  let pageTop: E2EScreenSampler.Sample
  let pageMid: E2EScreenSampler.Sample
  let band: E2EScreenSampler.Sample
  let titleThumb: [UInt8]?
  let sidebarTop: E2EScreenSampler.Sample
  let sidebarBottom: E2EScreenSampler.Sample
}
