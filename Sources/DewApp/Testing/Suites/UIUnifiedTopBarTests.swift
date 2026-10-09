import AppKit
import DewCore
import DewEngine

/// Unified top bar (request, 2026-09-29): the URL row sits on the page's own card, on a band coloured like the
/// page's top, so the bar and the page read as one piece — in every theme, not only Magic. Read from a window capture:
/// the band above the title pill against the page's first rows and the frame beside the card, and the faint divider along
/// the band's bottom.
extension UISuites {
  func addUnifiedTopBarTests(_ s: E2ESuite) {
    s.test("unified top bar: the URL row's band takes the page's top colour in every theme",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine, .captures]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let previous = app.preferences.colorScheme
      defer { app.preferences.colorScheme = previous; app.updatePalette() }
      let ids = try await ctx.workspace(d, "Band", tree: [("t", [])], urls: [try ctx.fixture("/theme/red.html")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let browser = try await ctx.readyBrowser(d, w, tabID)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      try await ctx.waitUntil("the band has the page's top colour (#ff0000)", timeout: 8) {
        guard case .solid(let c)? = tab.liveState.toolbarAppearance else { return false }
        return c.r > 0.9 && c.g < 0.1 && c.b < 0.1
      }

      for scheme in [ColorSchemeSetting.magic, .light] {
        app.preferences.colorScheme = scheme
        app.updatePalette()
        await ctx.sleep(0.6)
        let image = try ctx.unwrap(ctx.capture(w, "band-\(scheme.rawValue)"), "window capture")
        let scale = CGFloat(image.width) / w.frame.width, height = w.frame.height
        // Window coordinates (bottom-left origin). The band is the 40 pt above the page; the pill leaves its top 5 pt;
        // above the band, the 8 pt top margin shows the frame. Wide strips: a capture can come out shifted sideways by a
        // few points (seen after an appearance change), never vertically.
        let page = browser.view.convert(browser.view.bounds, to: nil)
        let x = page.minX + 24, width = page.width - 48
        let band = E2ERegion(image, NSRect(x: x, y: page.maxY + 36.5, width: width, height: 2), windowHeight: height, scale: scale)
        let top = E2ERegion(image, NSRect(x: x, y: page.maxY - 12, width: width, height: 8), windowHeight: height, scale: scale)
        let frame = E2ERegion(image, NSRect(x: x, y: page.maxY + 42, width: width, height: 4), windowHeight: height, scale: scale)
        guard let band, let top, let frame else { throw E2EFailure(description: "could not read the capture regions") }
        ctx.log("\(scheme.rawValue): band \(band.dominant), page top \(top.dominant), frame \(frame.dominant)")
        ctx.expect(top.dominant.close(to: E2ECapture.Pixel(hex: "#ff0000"), tolerance: 24), "\(scheme.rawValue): the page's top is its red band",
                   top.dominant.description)
        ctx.expect(band.dominant.close(to: top.dominant, tolerance: 10), "\(scheme.rawValue): the band is the page's top colour",
                   "band \(band.dominant), page \(top.dominant)")
        ctx.expect(band.fractionDiffering(fromDominant: 12) < 0.02, "\(scheme.rawValue): the band is one flat colour",
                   String(format: "%.1f%% off", band.fractionDiffering(fromDominant: 12) * 100))
        ctx.expect(!frame.dominant.close(to: band.dominant, tolerance: 40), "\(scheme.rawValue): the band is the page's colour, not the frame's",
                   "frame \(frame.dominant), band \(band.dominant)")
        // The faint divider (2026-09-30): the band's bottom pixel row, just off the band's colour.
        let line = E2ERegion(image, NSRect(x: x, y: page.maxY, width: width, height: 1 / scale), windowHeight: height, scale: scale)
        let aboveLine = E2ERegion(image, NSRect(x: x, y: page.maxY + 2, width: width, height: 1 / scale), windowHeight: height, scale: scale)
        guard let line, let aboveLine else { throw E2EFailure(description: "could not read the divider row") }
        ctx.log("\(scheme.rawValue): divider \(line.dominant), band above it \(aboveLine.dominant)")
        ctx.expect(!line.dominant.close(to: aboveLine.dominant, tolerance: 4) && line.dominant.close(to: aboveLine.dominant, tolerance: 24),
                   "\(scheme.rawValue): a faint divider along the band's bottom", "divider \(line.dominant), band \(aboveLine.dominant)")
      }
    }

    // The url/top bar must follow themes, blending with
    // the web app". Slack's header is a gradient over a white page without a theme colour: the band showed the white.
    s.test("unified top bar: a gradient header carries on across the band, end to end, in every theme",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine, .captures]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let previous = app.preferences.colorScheme
      defer { app.preferences.colorScheme = previous; app.updatePalette() }
      let ids = try await ctx.workspace(d, "Gradient", tree: [("t", [])], urls: [try ctx.fixture("/theme/gradient.html", ["kind": "slack"])])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let browser = try await ctx.readyBrowser(d, w, tabID)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      try await ctx.waitUntil("the band takes the header's gradient", timeout: 8) {
        if case .gradient? = tab.liveState.toolbarAppearance { return true }
        return false
      }
      guard case .gradient(let stops)? = tab.liveState.toolbarAppearance else { throw E2EFailure(description: "no gradient") }
      ctx.log("stops: " + stops.map { String(format: "%.3f %@", $0.location, $0.color.hex) }.joined(separator: ", "))
      ctx.metric("topbar.gradient_stops", Double(stops.count), unit: "count")
      ctx.expect(stops.count <= 8, "a handful of stops", "\(stops.count)")
      // The real ends of the page's edge (the fixture's CSS end colours), not the outer columns' centres.
      for (label, stop, css) in [("left", stops.first, "732201"), ("right", stops.last, "370305")] {
        let expected = try ctx.unwrap(RGBA(hex: css), "colour")
        let c = try ctx.unwrap(stop?.color, "\(label) stop")
        ctx.expect(max(abs(c.r - expected.r), abs(c.g - expected.g), abs(c.b - expected.b)) <= 2.5 / 255,
                   "the \(label) stop is the page's \(label) end (#\(css))", c.hex)
      }
      ctx.expect(browser.state.pageTopColor == nil, "Magic's sampled top is unchanged: no dominant colour in a gradient")
      ctx.expect(PaneToolbarTint.main(app, palette: app.palette).colorScheme == .dark, "light controls on the dark header")
      // The classification runs on the main thread at each analysed capture: it must stay negligible.
      if let edge = browser.state.pageTopEdge {
        let t0 = e2eNowNs()
        for _ in 0..<100 { _ = edge.toolbarAppearance() }
        ctx.metric("topbar.classify_ms", Double(e2eNowNs() - t0) / 1e6 / 100)
        ctx.metric("topbar.edge_columns", Double(edge.columns.count), unit: "count")
      }
      let stats = DewEngineBootstrap.diagnostics(browser)
      for key in ["topColorSampleCount", "topStripAnalysisMicros", "topEdgeMeasureMicros", "lastTopSampleSurfaceWidth",
                  "lastTopSampleExpectedWidth", "topSampleGeometryDiscards"] {
        ctx.log("\(key) = \((stats[key] as? NSNumber)?.doubleValue ?? -1)")
      }

      for scheme in [ColorSchemeSetting.magic, .light] {
        app.preferences.colorScheme = scheme
        app.updatePalette()
        await ctx.sleep(0.6)
        let image = try ctx.unwrap(ctx.capture(w, "gradient-band-\(scheme.rawValue)"), "window capture")
        let scale = CGFloat(image.width) / w.frame.width, height = w.frame.height
        let page = browser.view.convert(browser.view.bounds, to: nil)
        // Across the band: above the controls (the pill leaves the band's top 5 pt), clear of the card's rounded corners.
        for f in [0.02, 0.25, 0.5, 0.75, 0.98] {
          let x = page.minX + (page.width - 4) * f
          let band = E2ERegion(image, NSRect(x: x, y: page.maxY + 36.5, width: 4, height: 2), windowHeight: height, scale: scale)
          let top = E2ERegion(image, NSRect(x: x, y: page.maxY - 12, width: 4, height: 8), windowHeight: height, scale: scale)
          guard let band, let top else { throw E2EFailure(description: "could not read the capture regions") }
          ctx.log("\(scheme.rawValue) @\(Int(f * 100))%: band \(band.mean), page top \(top.mean)")
          ctx.expect(band.mean.close(to: top.mean, tolerance: 4), "\(scheme.rawValue): at \(Int(f * 100))% the band is the page's top colour",
                     "band \(band.mean), page \(top.mean)")
        }
      }
    }

    s.test("unified top bar: in split screen each card's band carries on its own page's gradient",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine, .captures]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Split gradients", tree: [("t", [])], urls: [try ctx.fixture("/theme/gradient.html", ["kind": "slack"])])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let mainBrowser = try await ctx.readyBrowser(d, w, tabID)
      let main = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      let ws = try ctx.unwrap(app.currentWorkspace, "workspace")
      let side = try ctx.unwrap(app.actions.createTab(in: ws, url: try ctx.fixture("/theme/gradient.html", ["kind": "ramp"]),
                                                      switchToTab: true, displayInSideView: true), "side page")
      app.effects.setSplitScreen(open: true)
      ctx.onCleanup { app.effects.setSplitScreen(open: false) }
      try await ctx.waitUntil("the side page shows", timeout: 10) {
        guard let b = app.runtime.browser(for: side) else { return false }
        return b.view.window === w && !b.state.isLoading && b.state.url?.path == "/theme/gradient.html"
      }
      let sideBrowser = try ctx.unwrap(app.runtime.browser(for: side), "side browser")
      // Both pages are narrower now: each is measured again at its new width once the panel has settled.
      @MainActor func measuredWidth(_ b: any BrowserHandle) -> Double {
        (DewEngineBootstrap.diagnostics(b)["lastTopSampleExpectedWidth"] as? NSNumber)?.doubleValue ?? 0
      }
      @MainActor func state() -> String {
        "main \(String(describing: main.liveState.toolbarAppearance)) measured \(measuredWidth(mainBrowser)) of \(mainBrowser.view.bounds.width) pt; "
          + "side \(String(describing: side.liveState.toolbarAppearance)) measured \(measuredWidth(sideBrowser)) of \(sideBrowser.view.bounds.width) pt"
      }
      let both = await ctx.poll(timeout: 8) {
        guard case .gradient(let m)? = main.liveState.toolbarAppearance, case .gradient(let s)? = side.liveState.toolbarAppearance,
              let mainFirst = m.first?.color, let sideFirst = s.first?.color else { return false }
        return mainFirst.r > sideFirst.r && sideFirst.b > mainFirst.b
          && abs(measuredWidth(mainBrowser) - Double(mainBrowser.view.bounds.width * w.backingScaleFactor)) < 2
      }
      ctx.log(state())
      try ctx.require(both, "both bands are their own page's gradient, the main one measured at its split width", state())
      await ctx.sleep(0.6)
      let image = try ctx.unwrap(ctx.capture(w, "split-gradients"), "window capture")
      let scale = CGFloat(image.width) / w.frame.width, height = w.frame.height
      for (label, browser) in [("main", mainBrowser), ("side", sideBrowser)] {
        let page = browser.view.convert(browser.view.bounds, to: nil)
        for f in [0.04, 0.5, 0.96] {
          let x = page.minX + (page.width - 4) * f
          let band = E2ERegion(image, NSRect(x: x, y: page.maxY + 36.5, width: 4, height: 2), windowHeight: height, scale: scale)
          let top = E2ERegion(image, NSRect(x: x, y: page.maxY - 12, width: 4, height: 8), windowHeight: height, scale: scale)
          guard let band, let top else { throw E2EFailure(description: "could not read the capture regions") }
          ctx.log("\(label) @\(Int(f * 100))%: band \(band.mean), page top \(top.mean)")
          ctx.expect(band.mean.close(to: top.mean, tolerance: 4), "\(label) card at \(Int(f * 100))%: the band is its page's top colour",
                     "band \(band.mean), page \(top.mean)")
        }
      }
    }

    // The top bar must not jump to white when scrolling stops, or stay stuck on white. The page's top colour is the top of the document (WebKit): a black header that scrolls
    // away over a changing light feed keeps the band black; back at the top, the top is sampled again.
    s.test("unified top bar: scrolling keeps the page's top colour; back at the top it is sampled again",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Scroll", tree: [("t", [])], urls: [try ctx.fixture("/theme/scroll.html")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let browser = try await ctx.readyBrowser(d, w, tabID)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      @MainActor func stats() -> [String: Any] { DewEngineBootstrap.diagnostics(browser) }
      @MainActor func captures() -> Int { (stats()["topColorSampleCount"] as? NSNumber)?.intValue ?? -1 }
      @MainActor func band() -> RGBA? { if case .solid(let c)? = tab.liveState.toolbarAppearance { return c } else { return nil } }
      @MainActor func look() -> String { "band \(band()?.hex ?? String(describing: tab.liveState.toolbarAppearance)), Magic \(browser.state.pageTopColor?.hex ?? "nil")" }
      @MainActor func isBlack(_ c: RGBA?) -> Bool { c.map { $0.r < 0.15 && $0.g < 0.15 && $0.b < 0.15 } ?? false }
      @MainActor func isBlue(_ c: RGBA?) -> Bool { c.map { $0.r < 0.12 && $0.b > 0.3 } ?? false }
      try await ctx.waitUntil("the band and Magic take the black header", timeout: 8) { isBlack(band()) && isBlack(browser.state.pageTopColor) }
      await ctx.sleep(1.5)

      _ = try await browser.evaluateJavaScript("scrollTo(0, 1500); scrollY")
      try await ctx.waitUntil("the page reports it left its top", timeout: 3) { browser.state.pageScrolledFromTop }
      let away = captures()
      let reportsAway = (stats()["pageColorReportCount"] as? NSNumber)?.intValue ?? -1
      ctx.log("left the top: reports \(reportsAway)")
      // The feed keeps changing (every 200 ms) under the top edge.
      await ctx.sleep(3)
      ctx.log("scrolled down 3 s: \(look()), captures +\(captures() - away)")
      ctx.expect(captures() == away, "nothing captured while the page is away from its top", "+\(captures() - away)")
      ctx.expect(isBlack(band()) && isBlack(browser.state.pageTopColor), "the band and Magic keep the top's black", look())
      // The header changes out of view: nothing to see until the page is back at its top.
      _ = try await browser.evaluateJavaScript("document.getElementById('header').style.background = '#0b2a6f'; 1")
      await ctx.sleep(1.5)
      ctx.expect(isBlack(band()) && captures() == away, "a change out of view changes nothing yet", look())

      _ = try await browser.evaluateJavaScript("scrollTo(0, 0); scrollY")
      let back = await ctx.poll(timeout: 3) { isBlue(band()) && isBlue(browser.state.pageTopColor) }
      let diag = stats()
      ctx.log("back at the top: \(look()), captures +\(captures() - away), scrolled \(browser.state.pageScrolledFromTop), sampled "
              + "\(browser.state.topEdgeSampled), reports \(diag["pageColorReportCount"] ?? "-"), scroll discards \(diag["topSampleScrollDiscards"] ?? "-"), "
              + "geometry discards \(diag["topSampleGeometryDiscards"] ?? "-"), page scrollY \(try await browser.evaluateJavaScript("scrollY") ?? "?")")
      if let edge = browser.state.pageTopEdge {
        let tail = edge.columns.suffix(3).map { String(format: "%@ dev %.3f in %.2f", $0.mean.hex, $0.deviation, $0.withinTolerance) }
        ctx.log("edge after the return: \(edge.columns.count) columns, end \(edge.end), trailing \(edge.trailing.hex), last columns \(tail), "
                + "classified \(String(describing: edge.toolbarAppearance()))")
      }
      ctx.expect(back, "back at the top, the band and Magic take the header's new blue", look())
      ctx.expect(captures() - away >= 1 && captures() - away <= 2, "sampled once back at the top", "+\(captures() - away)")

      // Scrolling down and back again and again (a capture can be under way when the page leaves its top): never the feed.
      _ = try await browser.evaluateJavaScript("document.getElementById('header').style.background = '#111111'; 1")
      var looks: [String] = []
      for i in 0..<12 {
        _ = try await browser.evaluateJavaScript("scrollTo(0, \(i % 2 == 0 ? 900 : 0)); 1")
        for _ in 0..<(i % 3 == 0 ? 40 : 12) {
          let l = look()
          if looks.last != l { looks.append(l) }
          if let c = band(), c.r > 0.5 { looks.append("✗ light band \(c.hex)") }
          if let c = browser.state.pageTopColor, c.r > 0.5 { looks.append("✗ light Magic \(c.hex)") }
          await ctx.sleep(0.01)
        }
      }
      _ = try await browser.evaluateJavaScript("scrollTo(0, 0); 1")
      let settled = await ctx.poll(timeout: 3) { isBlack(band()) && isBlack(browser.state.pageTopColor) }
      ctx.log("down and back: " + looks.joined(separator: " → ") + "; scroll discards \((stats()["topSampleScrollDiscards"] as? NSNumber)?.intValue ?? -1)")
      ctx.expect(!looks.contains { $0.hasPrefix("✗") }, "never the feed's light colour", looks.filter { $0.hasPrefix("✗") }.joined(separator: ", "))
      ctx.expect(settled, "at the top again: the header's black", look())
    }

    s.test("unified top bar: a page opened scrolled down isn't sampled until it reaches its top; going back shows its own look",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Scrolled", tree: [("t", [])], urls: [try ctx.fixture("/theme/scroll.html", ["n": "a"])])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let browser = try await ctx.readyBrowser(d, w, tabID)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      @MainActor func captures() -> Int { (DewEngineBootstrap.diagnostics(browser)["topColorSampleCount"] as? NSNumber)?.intValue ?? -1 }
      @MainActor func band() -> RGBA? { if case .solid(let c)? = tab.liveState.toolbarAppearance { return c } else { return nil } }
      @MainActor func state() -> String {
        "band \(band()?.hex ?? "-"), Magic \(browser.state.pageTopColor?.hex ?? "nil"), document \(browser.state.documentURL?.query ?? "-"), "
          + "scrolled \(browser.state.pageScrolledFromTop), sampled \(browser.state.topEdgeSampled)"
      }
      @MainActor func isBlack(_ c: RGBA?) -> Bool { c.map { $0.r < 0.15 && $0.g < 0.15 && $0.b < 0.15 } ?? false }
      @MainActor func isBlue(_ c: RGBA?) -> Bool { c.map { $0.r < 0.12 && $0.b > 0.3 } ?? false }
      try await ctx.waitUntil("page A's black header", timeout: 8) { isBlack(band()) }
      await ctx.sleep(1.5)
      _ = try await browser.evaluateJavaScript("scrollTo(0, 1200); 1")
      try await ctx.waitUntil("A scrolled down", timeout: 3) { browser.state.pageScrolledFromTop }

      // A page never shown before, opened scrolled down (like an anchor): its top isn't sampled until it gets there.
      browser.load(try ctx.fixture("/theme/scroll.html", ["n": "b", "header": "0b2a6f", "start": "1500"]))
      try await ctx.waitUntil("page B is scrolled down", timeout: 8) {
        browser.state.documentURL?.query?.contains("n=b") == true && browser.state.pageScrolledFromTop
      }
      let opened = captures()
      await ctx.sleep(2.5)
      ctx.log("B opened scrolled, 2.5 s: \(state()), captures +\(captures() - opened)")
      ctx.expect(captures() == opened && !browser.state.topEdgeSampled, "nothing sampled while B is away from its top", state())
      _ = try await browser.evaluateJavaScript("scrollTo(0, 0); 1")
      try await ctx.waitUntil("at its top, B's blue", timeout: 3) { isBlue(band()) }

      // Back to A, its scroll position restored: A's own look, not B's blue or the feed's light colour.
      var looks: [String] = []
      browser.goBack()
      let deadline = Date().addingTimeInterval(3.5)
      while Date() < deadline {
        let l = state()
        if looks.last != l { looks.append(l) }
        await ctx.sleep(0.01)
      }
      ctx.log("back to A: " + looks.joined(separator: "\n    → "))
      ctx.expect(browser.state.url?.query?.contains("n=a") == true, "back on A", state())
      let scrolled = try await browser.evaluateJavaScript("scrollY")
      ctx.log("A's scroll position after going back: \(scrolled ?? "?")")
      ctx.expect(isBlack(band()), "A's own black, 3.5 s after going back", state())
    }

    s.test("unified top bar: the band fades from one look to the next without showing what's under it",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine, .captures]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let previous = app.preferences.colorScheme
      defer { app.preferences.colorScheme = previous; app.updatePalette() }
      app.preferences.colorScheme = .light  // a light frame around the card: showing through would be plain to see
      app.updatePalette()
      let ids = try await ctx.workspace(d, "Fade", tree: [("t", [])], urls: [try ctx.fixture("/theme/scroll.html", ["mutate": "0"])])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let browser = try await ctx.readyBrowser(d, w, tabID)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      @MainActor func band() -> RGBA? { if case .solid(let c)? = tab.liveState.toolbarAppearance { return c } else { return nil } }
      try await ctx.waitUntil("the black header", timeout: 8) { band().map { $0.r < 0.15 && $0.b < 0.15 } ?? false }
      await ctx.sleep(1.5)
      _ = try await browser.evaluateJavaScript("document.getElementById('header').style.background = '#0b2a6f'; 1")
      try await ctx.waitUntil("the new look arrives", timeout: 4) { band().map { $0.b > 0.3 } ?? false }
      // Read the band as often as the window can be captured through the fade (0.2 s) and a little after.
      var samples: [E2ECapture.Pixel] = []
      let end = Date().addingTimeInterval(0.45)
      while Date() < end {
        guard let image = ctx.capture(w, "fade-\(samples.count)") else { break }
        let scale = CGFloat(image.width) / w.frame.width
        let page = browser.view.convert(browser.view.bounds, to: nil)
        if let r = E2ERegion(image, NSRect(x: page.midX - 20, y: page.maxY + 36.5, width: 40, height: 2), windowHeight: w.frame.height, scale: scale) {
          samples.append(r.mean)
        }
      }
      ctx.log("band through the fade: " + samples.map(\.description).joined(separator: " "))
      ctx.metric("topbar.fade_captures", Double(samples.count), unit: "count")
      ctx.expect(samples.count >= 3, "several reads through the fade", "\(samples.count)")
      // Ends on the blue: within a second (a capture can lag the screen when the system is busy), never stuck.
      var last = samples.last
      let settleEnd = Date().addingTimeInterval(1)
      while !(last.map { $0.b > 0x55 } ?? false), Date() < settleEnd, let image = ctx.capture(w, "fade-settle") {
        let scale = CGFloat(image.width) / w.frame.width
        let page = browser.view.convert(browser.view.bounds, to: nil)
        last = E2ERegion(image, NSRect(x: page.midX - 20, y: page.maxY + 36.5, width: 40, height: 2), windowHeight: w.frame.height,
                         scale: scale)?.mean
        if let last { samples.append(last) }
        await ctx.sleep(0.05)
      }
      ctx.log("band through the fade and after: " + samples.map(\.description).joined(separator: " "))
      // Every frame between black (#111111) and the blue (#0b2a6f), never toward the light frame.
      let leaks = samples.filter { $0.r > 0x30 || $0.g > 0x45 || $0.b > 0x80 }
      ctx.expect(leaks.isEmpty, "never lighter than the two looks", leaks.map(\.description).joined(separator: " "))
      ctx.expect(last.map { $0.b > 0x55 } ?? false, "ends on the blue", "\(last?.description ?? "-") (model \(band()?.hex ?? "-"))")
    }

    s.test("unified top bar: a hard split, detail along the top or a light-to-dark ramp keep a flat band",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Flat band", tree: [("t", [])], urls: [try ctx.fixture("/theme/gradient.html", ["kind": "ramp"])])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let browser = try await ctx.readyBrowser(d, w, tabID)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      try await ctx.waitUntil("a smooth ramp is a gradient", timeout: 8) {
        if case .gradient? = tab.liveState.toolbarAppearance { return true }
        return false
      }
      for (kind, expected) in [("split", "the dominant white"), ("busy", "the white background"), ("mixed", "the white background")] {
        browser.load(try ctx.fixture("/theme/gradient.html", ["kind": kind]))
        try await ctx.waitUntil("\(kind): the new page's top is analysed", timeout: 8) {
          browser.state.documentURL?.query?.contains("kind=\(kind)") == true && browser.state.topEdgeSampled
        }
        await ctx.sleep(0.3)
        let appearance = tab.liveState.toolbarAppearance
        ctx.log("\(kind): \(String(describing: appearance)), edge columns \(browser.state.pageTopEdge?.columns.count ?? 0)")
        guard case .solid(let c)? = appearance else {
          ctx.expect(false, "\(kind): a flat band", String(describing: appearance))
          continue
        }
        ctx.expect(c.r > 0.9 && c.g > 0.9 && c.b > 0.9, "\(kind): \(expected)", c.hex)
      }
    }

    s.test("unified top bar: a link on the same site keeps the band until the next page's top is sampled",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Hold", tree: [("t", [])], urls: [try ctx.fixture("/theme/gradient.html", ["kind": "slack"])])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let browser = try await ctx.readyBrowser(d, w, tabID)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      try await ctx.waitUntil("the band takes the header's gradient", timeout: 8) {
        if case .gradient? = tab.liveState.toolbarAppearance { return true }
        return false
      }
      for round in 1...3 {
        let kind = round % 2 == 1 ? "ramp" : "slack"
        browser.load(try ctx.fixture("/theme/gradient.html", ["kind": kind, "n": "\(round)"]))
        // Every run-loop turn until the new page's gradient shows: never the page's white background in between.
        var looks: [String] = []
        let arrived = await ctx.poll(timeout: 6, interval: 0.004) {
          let look: String
          switch tab.liveState.toolbarAppearance {
          case .solid(let c)?: look = "solid \(c.hex)"
          case .gradient(let stops)?: look = "gradient from \(stops.first?.color.hex ?? "-")"
          case nil: look = "none"
          }
          if looks.last != look { looks.append(look) }
          return browser.state.documentURL?.query?.contains("n=\(round)") == true && browser.state.topEdgeSampled
            && look.hasPrefix("gradient from \(kind == "ramp" ? "1D" : "73")")
        }
        ctx.log("round \(round) (\(kind)): " + looks.joined(separator: " → "))
        ctx.expect(arrived, "round \(round): the next page's gradient shows")
        ctx.expect(!looks.contains { $0.hasPrefix("solid") || $0 == "none" }, "round \(round): no flat band in between", looks.joined(separator: " → "))
      }
    }

    s.test("unified top bar: a page's top is measured again once a resize or zoom settles, never during it",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Resize", tree: [("t", [])], urls: [try ctx.fixture("/theme/red.html")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let browser = try await ctx.readyBrowser(d, w, tabID)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      let original = w.frame
      defer { w.setFrame(original, display: true); browser.setZoomLevel(0) }
      @MainActor func captures() -> Int { (DewEngineBootstrap.diagnostics(browser)["topColorSampleCount"] as? NSNumber)?.intValue ?? -1 }
      @MainActor func pageWidth() -> CGFloat { browser.view.bounds.width }
      /// The header's flat part, within the display → sRGB conversion's unit either way.
      @MainActor func isFlatHeader() -> Bool {
        guard case .solid(let c)? = tab.liveState.toolbarAppearance else { return false }
        return abs(c.r - 0x1D / 255.0) < 2.5 / 255 && abs(c.g - 0x2B / 255.0) < 2.5 / 255 && abs(c.b - 0x53 / 255.0) < 2.5 / 255
      }
      @MainActor func look() -> String { String(describing: tab.liveState.toolbarAppearance) }
      /// A live drag: a new window width every few frames.
      @MainActor func drag(by delta: CGFloat, steps: Int = 16) async {
        let start = w.frame
        for i in 1...steps {
          var f = start
          f.size.width = start.width + delta * CGFloat(i) / CGFloat(steps)
          w.setFrame(f, display: true)
          await ctx.sleep(0.06)
        }
      }
      // As narrow as the window goes, and room to widen it by 360 pt.
      let screen = try ctx.unwrap(w.screen?.visibleFrame, "screen")
      var narrow = w.frame
      narrow.size.width = max(w.minSize.width, 400)
      narrow.origin.x = screen.minX
      w.setFrame(narrow, display: true)
      await ctx.sleep(0.8)
      if w.frame.maxX + 360 > screen.maxX { try ctx.skip("no room on this screen to widen the window by 360 pt") }
      let narrowPage = pageWidth()
      // Flat up to 40 CSS px past the narrow page's right edge, then a ramp: one colour now, a gradient 360 pt wider.
      browser.load(try ctx.fixture("/theme/gradient.html", ["kind": "wide", "flat": "\(Int(narrowPage) + 40)", "to": "\(Int(narrowPage) + 240)"]))
      try await ctx.waitForJS(browser, "document.documentElement.dataset.kind === 'wide' && window.__ready === true", timeout: 10)
      ctx.log("narrow page \(narrowPage) pt")
      let flat = await ctx.poll(timeout: 6) { isFlatHeader() }
      ctx.log("narrow: \(look())")
      try ctx.require(flat, "a narrow page's top is one colour", look())
      await ctx.sleep(1.5)

      @MainActor func check(_ label: String, expectGradient: Bool, _ change: () async -> Void) async throws {
        let before = captures()
        await change()
        let during = captures() - before
        ctx.metric("topbar.captures_while_changing", Double(during), unit: "count")
        ctx.expect(during == 0, "\(label): nothing captured while it keeps changing", "\(during)")
        let measured = await ctx.poll(timeout: 4) {
          if case .gradient? = tab.liveState.toolbarAppearance { return expectGradient }
          return !expectGradient && isFlatHeader()
        }
        ctx.log("\(label): \(look())")
        ctx.expect(measured, "\(label): measured once it settles", look())
        await ctx.sleep(1.5)
        let settled = captures() - before
        ctx.metric("topbar.captures_after_settling", Double(settled), unit: "count")
        ctx.expect(settled >= 1 && settled <= 2, "\(label): one capture after it settles", "\(settled)")
      }
      try await check("wider: the ramp comes into view", expectGradient: true) { await drag(by: 360) }
      // Zoomed in, the same page is narrower in CSS px: the ramp leaves the view without any width change.
      try await check("zoomed to 175 %", expectGradient: false) { browser.setZoomLevel(log(1.75) / log(1.2)); await ctx.sleep(0.1) }
      try await check("zoomed back", expectGradient: true) { browser.setZoomLevel(0); await ctx.sleep(0.1) }
      try await check("narrower again", expectGradient: false) { await drag(by: -360) }
    }

    // Found (2026-09-29): after the first navigation there was no back button, and a page with both a previous
    // and a next page showed only one of them.
    s.test("top bar: back after the first navigation; back and forward together in the middle of the history",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "History", tree: [("t", [])], urls: [try ctx.fixture("/theme/red.html")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let browser = try await ctx.readyBrowser(d, w, tabID)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      @MainActor func buttons() -> (back: NSRect?, forward: NSRect?) {
        (E2EViewFrames.frame("topbar.back", in: w), E2EViewFrames.frame("topbar.forward", in: w))
      }
      @MainActor func describe(_ b: (back: NSRect?, forward: NSRect?)) -> String {
        "back \(b.back.map(NSStringFromRect) ?? "none"), forward \(b.forward.map(NSStringFromRect) ?? "none"); state back=\(tab.liveState.canGoBack) forward=\(tab.liveState.canGoForward)"
      }
      ctx.expect(buttons().back == nil && buttons().forward == nil, "a fresh page: no back / forward", describe(buttons()))

      // Same-document navigations (pushState, as GitHub / YouTube / Linear do) and their history.back() never load, so
      // Chromium's loading-state callback (where back / forward used to come from) doesn't run.
      _ = try await browser.evaluateJavaScript("history.pushState({}, '', '/theme/red.html?step=2')")
      try await ctx.waitUntil("back shows after a same-document navigation", timeout: 3) {
        tab.liveState.canGoBack && buttons().back != nil
      }
      ctx.log("after pushState: \(describe(buttons()))")
      ctx.expect(buttons().forward == nil, "no forward after pushState", describe(buttons()))
      _ = try await browser.evaluateJavaScript("history.back()")
      try await ctx.waitUntil("forward alone after a same-document back", timeout: 3) {
        !tab.liveState.canGoBack && tab.liveState.canGoForward && buttons().back == nil && buttons().forward != nil
      }
      ctx.log("after history.back(): \(describe(buttons()))")

      // Real pages are usually still loading when the next page commits (and a slow one keeps loading after it). Chromium
      // reports back / forward only when loading starts or stops, so they used to lag until the load finished. The
      // streaming page commits at once and loads for 4 s (no-store: going back reloads it rather than using the cache).
      let slow = try ctx.fixture("/slow-body", ["ms": "4000", "chunks": "8"])
      browser.load(slow)
      try await ctx.waitUntil("back alone shows while the first navigation's page is still loading", timeout: 2) {
        tab.liveState.isLoading && browser.state.url?.path == "/slow-body" && tab.liveState.canGoBack && !tab.liveState.canGoForward
          && buttons().back != nil && buttons().forward == nil
      }
      ctx.log("first navigation, page still loading: \(describe(buttons()))")
      ctx.expect((buttons().back?.width ?? 0) >= 20, "back is full size", describe(buttons()))
      ctx.capture(w, "back-only")
      try await ctx.waitUntil("the streaming page finished", timeout: 10) { !tab.liveState.isLoading }

      // Back to it: Chromium restores it from the back-forward cache (no load at all) …
      try await ctx.loadFixture(browser, "/theme/blue.html")
      browser.goBack()
      try await ctx.waitUntil("back and forward both show on a page restored from the back-forward cache", timeout: 2) {
        browser.state.url?.path == "/slow-body" && tab.liveState.canGoBack && tab.liveState.canGoForward
          && buttons().back != nil && buttons().forward != nil
      }
      ctx.log("back to a cached page (\(tab.liveState.isLoading ? "loading" : "not loading")): \(describe(buttons()))")
      await ctx.sleep(0.4)  // the buttons scale in
      let both = buttons()
      ctx.capture(w, "back-and-forward")
      let back = try ctx.unwrap(both.back, "back"), forward = try ctx.unwrap(both.forward, "forward")
      ctx.expect(back.width >= 20 && forward.width >= 20, "both full size", describe(both))
      ctx.expect(back.maxX <= forward.minX + 1, "side by side, back first", describe(both))

      // A new page opened from the middle of the history drops forward as soon as it commits, not when it has loaded.
      browser.load(try ctx.fixture("/slow-body", ["ms": "4000", "chunks": "8", "n": "2"]))
      try await ctx.waitUntil("forward goes as soon as a new page commits in the middle of the history", timeout: 2) {
        tab.liveState.isLoading && browser.state.url?.query?.contains("n=2") == true && tab.liveState.canGoBack
          && !tab.liveState.canGoForward && buttons().back != nil && buttons().forward == nil
      }
      ctx.log("new page from the middle, still loading: \(describe(buttons()))")
    }

    // 2026-09-29: in split screen the side page gets its own row — back / forward and its title pill — and the
    // right-hand buttons are on the right panel's row while it's open, back on the main one when it closes. They just
    // show in the other place: no slide across, no animation.
    s.test("split screen: the side page has its own back / forward row; the right-hand buttons move to it without sliding",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Side row", tree: [("t", [])], urls: [try ctx.fixture("/theme/red.html")])
      try await ctx.clickRow(d, w, try ctx.unwrap(ids["t"], "tab"))
      let mainBrowser = try await ctx.readyBrowser(d, w, try ctx.unwrap(ids["t"], "tab"))
      let ws = try ctx.unwrap(app.currentWorkspace, "workspace")
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      let closedSplit = try ctx.unwrap(frame("topbar.splitScreen"), "split screen button, panel closed")
      /// The split-screen button's frames every ~16 ms while the panel opens or closes (the card animates for ~0.3 s).
      @MainActor func splitButtonFrames() async -> [NSRect] {
        var frames: [NSRect] = []
        for _ in 0..<30 {
          await ctx.sleep(0.016)
          if let f = frame("topbar.splitScreen") { frames.append(f) }
        }
        return frames
      }
      @MainActor func stayed(_ frames: [NSRect], at rect: NSRect) -> Bool {
        !frames.isEmpty && frames.allSatisfy { abs($0.midX - rect.midX) <= 1 && abs($0.midY - rect.midY) <= 1 }
      }
      let side = try ctx.unwrap(app.actions.createTab(in: ws, url: try ctx.fixture("/theme/blue.html"), switchToTab: true,
                                                      displayInSideView: true), "side page")
      app.effects.setSplitScreen(open: true)
      ctx.onCleanup { app.effects.setSplitScreen(open: false) }
      let opening = await splitButtonFrames()
      ctx.log("split button closed \(NSStringFromRect(closedSplit)); opening \(opening.map { Int($0.midX) })")
      ctx.expect(stayed(opening, at: closedSplit), "opening the panel doesn't move the right-hand buttons",
                 opening.map(NSStringFromRect).joined(separator: " "))
      try await ctx.waitUntil("the side page shows", timeout: 10) {
        guard let b = app.runtime.browser(for: side) else { return false }
        return b.view.window === w && !b.state.isLoading && b.state.url?.path == "/theme/blue.html"
      }
      let sideBrowser = try ctx.unwrap(app.runtime.browser(for: side), "side browser")
      try await ctx.loadFixture(sideBrowser, "/theme/green.html")
      try await ctx.waitUntil("the side row has back", timeout: 5) { side.liveState.canGoBack && frame("topbar.side.back") != nil }
      await ctx.sleep(0.4)  // the buttons scale in
      let sidePage = sideBrowser.view.convert(sideBrowser.view.bounds, to: nil)
      let mainPage = mainBrowser.view.convert(mainBrowser.view.bounds, to: nil)
      let sideBack = try ctx.unwrap(frame("topbar.side.back"), "side back")
      let split = try ctx.unwrap(frame("topbar.splitScreen"), "split screen button")
      ctx.log("main page \(NSStringFromRect(mainPage)), side page \(NSStringFromRect(sidePage)), side back \(NSStringFromRect(sideBack)), split button \(NSStringFromRect(split)), main back \(frame("topbar.back").map(NSStringFromRect) ?? "none")")
      ctx.expect(sideBack.minX >= sidePage.minX - 1 && sideBack.maxX <= sidePage.maxX, "the side page's back is on the side card", NSStringFromRect(sideBack))
      ctx.expect(frame("topbar.back") == nil, "the main page (no history) shows no back", frame("topbar.back").map(NSStringFromRect) ?? "")
      ctx.expect(split.minX >= sidePage.minX && split.maxX <= sidePage.maxX, "the right-hand buttons are on the side card", NSStringFromRect(split))
      ctx.expect(split.minX >= sideBack.maxX, "after the side page's back / forward", NSStringFromRect(split))
      ctx.capture(w, "split-side-row")

      // The side row's back navigates the side page, not the main one.
      await E2EInput.click(at: NSPoint(x: sideBack.midX, y: sideBack.midY), in: w)
      try await ctx.waitForJS(sideBrowser, "location.pathname === '/theme/blue.html' && window.__ready === true", timeout: 10)
      try await ctx.waitUntil("the side row now has forward", timeout: 5) {
        side.liveState.canGoForward && !side.liveState.canGoBack && frame("topbar.side.forward") != nil && frame("topbar.side.back") == nil
      }
      ctx.expect(mainBrowser.state.url?.path == "/theme/red.html", "the main page didn't move", mainBrowser.state.url?.path ?? "-")

      // Closing the panel puts the buttons back on the main card, in the same place.
      app.effects.setSplitScreen(open: false)
      let closing = await splitButtonFrames()
      ctx.log("closing \(closing.map { Int($0.midX) })")
      ctx.expect(stayed(closing, at: split), "closing the panel doesn't move the right-hand buttons",
                 closing.map(NSStringFromRect).joined(separator: " "))
      try await ctx.waitUntil("the side row is gone", timeout: 5) { frame("topbar.side.forward") == nil }
      let mainCard = mainBrowser.view.convert(mainBrowser.view.bounds, to: nil)
      let back = try ctx.unwrap(frame("topbar.splitScreen"), "split screen button, panel closed again")
      ctx.expect(back.minX >= mainCard.minX && back.maxX <= mainCard.maxX, "the right-hand buttons are back on the main card", NSStringFromRect(back))
    }
  }
}

extension E2ERegion {
  /// The region's average colour (exact, unlike `dominant`'s 8-level bins: a gradient's colour can sit on a bin edge).
  var mean: E2ECapture.Pixel {
    var sum = (r: 0, g: 0, b: 0)
    for i in 0..<count { sum.r += Int(pixels[i * 4]); sum.g += Int(pixels[i * 4 + 1]); sum.b += Int(pixels[i * 4 + 2]) }
    let n = max(count, 1)
    return E2ECapture.Pixel(r: (sum.r + n / 2) / n, g: (sum.g + n / 2) / n, b: (sum.b + n / 2) / n)
  }
}
