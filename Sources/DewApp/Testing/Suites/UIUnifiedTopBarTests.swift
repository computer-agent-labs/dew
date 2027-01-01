#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// Unified top bar: the URL row sits on the page's own card, on a band colored like the
/// page's top, so the bar and the page read as one piece — in every theme, not only Magic. Read from a window capture:
/// the band above the title pill against the page's first rows and the frame beside the card, and the faint divider along
/// the band's bottom.
///
/// Window coordinates (bottom-left origin), from the page's top: the band is the strip under the window's top margin
/// (`bandHeight`); the row and its title pill leave the band's top 3 pt, read 1 to 3 pt down (`bandSampleY`, 2 tall).
private let bandHeight = ShellGeometry.topBarHeight - Metrics.appMargin
private let bandSampleY = bandHeight - 3

extension UISuites {
  func addUnifiedTopBarTests(_ s: E2ESuite) {
    s.test("unified top bar: the URL row's band takes the page's top color in every theme",
           requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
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
      try await ctx.waitUntil("the band has the page's top color (#ff0000)", timeout: 8) {
        guard case .solid(let c)? = tab.liveState.toolbarAppearance else { return false }
        return c.r > 0.9 && c.g < 0.1 && c.b < 0.1
      }
      // The band's red comes from the page's declared theme-color and can come before the page shows in the window. In
      // background mode, after other tests in the launch, the document stays hidden until about 1.1 s after it starts,
      // and until then the window shows the card's empty background under the red band.
      @MainActor func pageTop() -> E2ECapture.Pixel? {
        guard let image = E2ECapture.windowImage(w) else { return nil }
        let page = browser.view.convert(browser.view.bounds, to: nil)
        return E2ERegion(image, NSRect(x: page.minX + 24, y: page.maxY - 12, width: page.width - 48, height: 8),
                         windowHeight: w.frame.height, scale: CGFloat(image.width) / w.frame.width)?.dominant
      }
      let bandRed = e2eNowNs()
      try await ctx.waitUntil("the page shows in the window (its top is red)", timeout: 8, poll: 0.1) {
        pageTop()?.close(to: E2ECapture.Pixel(hex: "#ff0000"), tolerance: 24) ?? false
      }
      ctx.metric("topbar.page_shown_after_band", Double(e2eNowNs() - bandRed) / 1e6)

      for scheme in [ColorSchemeSetting.magic, .light] {
        app.preferences.colorScheme = scheme
        app.updatePalette()
        if scheme == .light {
          try await self.waitAppearance(ctx, in: w, dark: false)
        } else {
          try await self.windowAtRest(ctx, "palette settled (\(scheme.rawValue))", in: w)
        }
        let image = try ctx.unwrap(ctx.capture(w, "band-\(scheme.rawValue)"), "window capture")
        let scale = CGFloat(image.width) / w.frame.width, height = w.frame.height
        // The band is the `bandHeight` above the page, read above the pill (`bandSampleY`); above the band, the 8 pt top
        // margin shows the frame. Wide strips: a capture can come out shifted sideways by a
        // few points (seen after an appearance change), never vertically.
        let page = browser.view.convert(browser.view.bounds, to: nil)
        let x = page.minX + 24, width = page.width - 48
        let band = E2ERegion(image, NSRect(x: x, y: page.maxY + bandSampleY, width: width, height: 2), windowHeight: height, scale: scale)
        let top = E2ERegion(image, NSRect(x: x, y: page.maxY - 12, width: width, height: 8), windowHeight: height, scale: scale)
        let frame = E2ERegion(image, NSRect(x: x, y: page.maxY + bandHeight + 4, width: width, height: 4), windowHeight: height, scale: scale)
        guard let band, let top, let frame else { throw E2EFailure(description: "could not read the capture regions") }
        ctx.log("\(scheme.rawValue): band \(band.dominant), page top \(top.dominant), frame \(frame.dominant)")
        ctx.expect(top.dominant.close(to: E2ECapture.Pixel(hex: "#ff0000"), tolerance: 24), "\(scheme.rawValue): the page's top is its red band",
                   top.dominant.description)
        ctx.expect(band.dominant.close(to: top.dominant, tolerance: 10), "\(scheme.rawValue): the band is the page's top color",
                   "band \(band.dominant), page \(top.dominant)")
        ctx.expect(band.fractionDiffering(fromDominant: 12) < 0.02, "\(scheme.rawValue): the band is one flat color",
                   String(format: "%.1f%% off", band.fractionDiffering(fromDominant: 12) * 100))
        ctx.expect(!frame.dominant.close(to: band.dominant, tolerance: 40), "\(scheme.rawValue): the band is the page's color, not the frame's",
                   "frame \(frame.dominant), band \(band.dominant)")
        // The faint divider: the band's bottom pixel row, just off the band's color.
        let line = E2ERegion(image, NSRect(x: x, y: page.maxY, width: width, height: 1 / scale), windowHeight: height, scale: scale)
        let aboveLine = E2ERegion(image, NSRect(x: x, y: page.maxY + 2, width: width, height: 1 / scale), windowHeight: height, scale: scale)
        guard let line, let aboveLine else { throw E2EFailure(description: "could not read the divider row") }
        ctx.log("\(scheme.rawValue): divider \(line.dominant), band above it \(aboveLine.dominant)")
        ctx.expect(!line.dominant.close(to: aboveLine.dominant, tolerance: 4) && line.dominant.close(to: aboveLine.dominant, tolerance: 24),
                   "\(scheme.rawValue): a faint divider along the band's bottom", "divider \(line.dominant), band \(aboveLine.dominant)")
      }
    }

    // The address in the sidebar sits on the frame, not the page's band: its words and buttons take the window's
    // appearance. A page opened with the address already there gave it the band's (Magic on a dark Mac, a light page:
    // dark ink on the dark sidebar). Moved to the top bar it takes the band's, and back in the sidebar the window's again.
    s.test("unified top bar: with the address in the sidebar, the address takes the sidebar's appearance, not the page band's",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let previous = app.preferences.colorScheme
      let savedAddress = app.preferences.addressBarInSidebar
      let savedAppAppearance = NSApp.appearance
      let layout = E2ESidebarLayout(app.layout)
      ctx.onCleanup {
        app.setBoolPreference(.addressBarInSidebar, savedAddress)
        layout.restore(app.layout)
        NSApp.appearance = savedAppAppearance
        app.preferences.colorScheme = previous
        app.updatePalette()
      }
      // A dark Mac (the app's appearance, which Magic follows), Magic, the address in the docked sidebar.
      NSApp.appearance = NSAppearance(named: .darkAqua)
      app.preferences.colorScheme = .magic
      app.updatePalette()
      app.setLeftPanel(showing: true, floating: false)
      app.setBoolPreference(.addressBarInSidebar, true)
      try await ctx.waitUntil("the window is dark", timeout: 4) { ColorMath.isDark(w.effectiveAppearance) }
      try await self.windowAtRest(ctx, "dark sidebar settled", in: w)
      let ids = try await ctx.workspace(d, "Sidebar address ink", tree: [("t", [])], urls: [try ctx.fixture("/theme/cream.html")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      _ = try await ctx.readyBrowser(d, w, tabID)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      @MainActor func pill() -> TitlePill? {
        var view = E2EViewFrames.taggedView("topbar.titleArea", in: w)
        while let v = view, !(v is TitlePill) { view = v.superview }
        return view as? TitlePill
      }
      @MainActor func pillIsDark() -> Bool? { pill().map { ColorMath.isDark($0.effectiveAppearance) } }
      @MainActor func inSidebar() -> Bool {
        guard let f = E2EViewFrames.frame("topbar.titleArea", in: w), let sidebar = E2EViewFrames.frame("sidebar", in: w) else { return false }
        return sidebar.contains(CGPoint(x: f.midX, y: f.midY))
      }
      try await ctx.waitUntil("the page's band is light", timeout: 8) { tab.liveState.toolbarAppearance?.prefersLightScheme == true }
      try await ctx.waitUntil("the address is in the sidebar", timeout: 4) { inSidebar() }
      // Held for 1.5 s: what gave it the band's look was a later layout pass of the top bar.
      _ = await ctx.poll(timeout: 1.5) { pillIsDark() != true || pill()?.ink != nil }
      ctx.expect(pillIsDark() == true, "in the sidebar, the address is dark like the window, not light like the page's band",
                 "pill dark: \(String(describing: pillIsDark()))")
      ctx.expect(pill()?.ink == nil, "in the sidebar, the address has no band ink")
      app.setBoolPreference(.addressBarInSidebar, false)
      try await ctx.waitUntil("in the top bar, the address takes the light band's appearance", timeout: 4) {
        !inSidebar() && pillIsDark() == false
      }
      app.setBoolPreference(.addressBarInSidebar, true)
      try await ctx.waitUntil("back in the sidebar, the address is dark again", timeout: 4) {
        inSidebar() && pillIsDark() == true && pill()?.ink == nil
      }

      // Split screen: the sidebar shows the focused page's address (its own pill), on the frame as well.
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      ctx.onCleanup { if app.rightPanel.isShowingOrOpening { app.toggleSplitScreen() } }
      let side = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/theme/cream.html"), switchToTab: true,
                                                       displayInSideView: true), "side page")
      @MainActor func splitAddress() -> TitlePill? {
        var view = E2EViewFrames.taggedView("sidebar.address.titleBar", in: w)
        while let v = view, !(v is TitlePill) { view = v.superview }
        return view as? TitlePill
      }
      try await ctx.waitUntil("split screen: the side page shows and loads", timeout: 10) {
        guard let browser = d.e2eBrowser(tabID: side.id.uuidString) else { return false }
        return app.rightPanel.showing && !browser.state.isLoading && browser.state.url != nil
      }
      try await ctx.waitUntil("split screen: the sidebar shows the focused page's address", timeout: 4) { splitAddress() != nil }
      // Negative-assertion soak: verify a delayed top-bar layout pass never applies the page band's appearance.
      _ = await ctx.poll(timeout: 1.5) {
        guard let current = splitAddress() else { return true }
        return !ColorMath.isDark(current.effectiveAppearance) || current.ink != nil
      }
      let split = try ctx.unwrap(splitAddress(), "the sidebar's address in split screen")
      ctx.expect(ColorMath.isDark(split.effectiveAppearance), "split screen: the sidebar's address is dark like the window",
                 split.effectiveAppearance.name.rawValue)
      ctx.expect(split.ink == nil, "split screen: the sidebar's address has no band ink")
    }

    // Slack's header is a gradient over a white page without a theme color: the band carries the gradient, not the
    // white.
    s.test("unified top bar: a gradient header carries on across the band, end to end, in every theme",
           requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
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
      // The real ends of the page's edge (the fixture's CSS end colors), not the outer columns' centers.
      for (label, stop, css) in [("left", stops.first, "732201"), ("right", stops.last, "370305")] {
        let expected = try ctx.unwrap(RGBA(hex: css), "color")
        let c = try ctx.unwrap(stop?.color, "\(label) stop")
        ctx.expect(max(abs(c.r - expected.r), abs(c.g - expected.g), abs(c.b - expected.b)) <= 2.5 / 255,
                   "the \(label) stop is the page's \(label) end (#\(css))", c.hex)
      }
      ctx.expect(browser.state.pageTopColor == nil, "Magic's sampled top is unchanged: no dominant color in a gradient")
      ctx.expect(PaneToolbarTint.main(app, palette: app.palette).colorScheme == .dark, "light controls on the dark header")
      // The classification runs on the main thread at each analyzed capture: it must stay negligible.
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
        if scheme == .light {
          try await self.waitAppearance(ctx, in: w, dark: false)
        } else {
          try await self.windowAtRest(ctx, "gradient palette settled (\(scheme.rawValue))", in: w)
        }
        let image = try ctx.unwrap(ctx.capture(w, "gradient-band-\(scheme.rawValue)"), "window capture")
        let scale = CGFloat(image.width) / w.frame.width, height = w.frame.height
        let page = browser.view.convert(browser.view.bounds, to: nil)
        // Across the band: above the controls (`bandSampleY`), clear of the card's rounded corners.
        for f in [0.02, 0.25, 0.5, 0.75, 0.98] {
          let x = page.minX + (page.width - 4) * f
          let band = E2ERegion(image, NSRect(x: x, y: page.maxY + bandSampleY, width: 4, height: 2), windowHeight: height, scale: scale)
          let top = E2ERegion(image, NSRect(x: x, y: page.maxY - 12, width: 4, height: 8), windowHeight: height, scale: scale)
          guard let band, let top else { throw E2EFailure(description: "could not read the capture regions") }
          ctx.log("\(scheme.rawValue) @\(Int(f * 100))%: band \(band.mean), page top \(top.mean)")
          ctx.expect(band.mean.close(to: top.mean, tolerance: 4), "\(scheme.rawValue): at \(Int(f * 100))% the band is the page's top color",
                     "band \(band.mean), page \(top.mean)")
        }
      }
    }

    s.test("unified top bar: in split screen each card's band carries on its own page's gradient",
           requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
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
      try await self.windowAtRest(ctx, "split gradients settled", in: w)
      let image = try ctx.unwrap(ctx.capture(w, "split-gradients"), "window capture")
      let scale = CGFloat(image.width) / w.frame.width, height = w.frame.height
      // The focused card's corner marks (`SplitFocusCorners`: a 3 pt border reaching 24 pt from each corner) lie over
      // its band's ends: the ends are read just inside them, at the same places on both cards.
      let cornerMarkReach: CGFloat = 24
      let inset = cornerMarkReach + 8
      for (label, browser) in [("main", mainBrowser), ("side", sideBrowser)] {
        let page = browser.view.convert(browser.view.bounds, to: nil)
        let places: [(String, CGFloat)] = [("left", page.minX + inset), ("middle", page.minX + (page.width - 4) / 2),
                                           ("right", page.maxX - inset - 4)]
        for (place, x) in places {
          let band = E2ERegion(image, NSRect(x: x, y: page.maxY + bandSampleY, width: 4, height: 2), windowHeight: height, scale: scale)
          let top = E2ERegion(image, NSRect(x: x, y: page.maxY - 12, width: 4, height: 8), windowHeight: height, scale: scale)
          guard let band, let top else { throw E2EFailure(description: "could not read the capture regions") }
          ctx.log("\(label) @\(place): band \(band.mean), page top \(top.mean)")
          ctx.expect(band.mean.close(to: top.mean, tolerance: 4), "\(label) card at its \(place): the band is its page's top color",
                     "band \(band.mean), page \(top.mean)")
        }
      }
    }

    // Scrolled, the band never jumps to white or waits for the scroll to stop. Scrolled from the top, the band shows
    // what's under the bar, read from the page's layout (no capture); Magic
    // keeps the top's color (the top of the document); back at the top, the top is sampled again.
    s.test("unified top bar: scrolled, the band shows the page under the bar without a capture; back at the top it is sampled again",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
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
      try await ctx.waitUntil("the band and Magic take the black header", timeout: 8) {
        isBlack(band()) && isBlack(browser.state.pageTopColor) && Self.topSampleIdle(browser)
      }

      _ = try await browser.evaluateJavaScript("scrollTo(0, 1500); scrollY")
      try await ctx.waitUntil("the page reports it left its top", timeout: 3) { browser.state.pageScrolledFromTop }
      let away = captures()
      try await ctx.waitUntil("the band takes the feed under the bar", timeout: 2) { Self.isFeed(band()) }
      // The feed keeps changing (every 200 ms) under the top edge: soak 3 s to verify nothing is captured.
      _ = await ctx.poll(timeout: 3) { captures() != away || !Self.isFeed(band()) || !isBlack(browser.state.pageTopColor) }
      ctx.log("scrolled down 3 s: \(look()), captures +\(captures() - away), under the bar \(stats()["underBar"] ?? "-")")
      ctx.expect(captures() == away, "nothing captured while the page is away from its top", "+\(captures() - away)")
      ctx.expect(Self.isFeed(band()) && isBlack(browser.state.pageTopColor), "the band shows the feed; Magic keeps the top's black", look())
      // The header changes out of view: soak 1.5 s to verify nothing is captured until it's back under the bar.
      _ = try await browser.evaluateJavaScript("document.getElementById('header').style.background = '#0b2a6f'; 1")
      _ = await ctx.poll(timeout: 1.5) { !Self.isFeed(band()) || captures() != away }
      ctx.expect(Self.isFeed(band()) && captures() == away, "a change out of view changes nothing yet", look())

      _ = try await browser.evaluateJavaScript("scrollTo(0, 0); scrollY")
      let back = await ctx.poll(timeout: 3) { isBlue(band()) && isBlue(browser.state.pageTopColor) }
      let diag = stats()
      ctx.log("back at the top: \(look()), captures +\(captures() - away), scrolled \(browser.state.pageScrolledFromTop), sampled "
              + "\(browser.state.topEdgeSampled), reports \(diag["pageColorReportCount"] ?? "-"), scroll discards \(diag["topSampleScrollDiscards"] ?? "-"), "
              + "geometry discards \(diag["topSampleGeometryDiscards"] ?? "-"), page scrollY \(try await browser.evaluateJavaScript("scrollY") ?? "?")")
      ctx.expect(back, "back at the top, the band and Magic take the header's new blue", look())
      ctx.expect(captures() - away >= 1 && captures() - away <= 2, "sampled once back at the top", "+\(captures() - away)")

      // Scrolling down and back again and again (a capture can be under way when the page leaves its top): Magic never
      // takes the feed, and the band ends on the header's black.
      _ = try await browser.evaluateJavaScript("document.getElementById('header').style.background = '#111111'; 1")
      var looks: [String] = []
      for i in 0..<12 {
        _ = try await browser.evaluateJavaScript("scrollTo(0, \(i % 2 == 0 ? 900 : 0)); 1")
        for _ in 0..<(i % 3 == 0 ? 40 : 12) {
          let l = look()
          if looks.last != l { looks.append(l) }
          if let c = browser.state.pageTopColor, c.r > 0.5 { looks.append("✗ light Magic \(c.hex)") }
          await ctx.sleep(0.01)   // 10 ms sampling cadence across rapid down/up scroll cycles
        }
      }
      _ = try await browser.evaluateJavaScript("scrollTo(0, 0); 1")
      let settled = await ctx.poll(timeout: 3) { isBlack(band()) && isBlack(browser.state.pageTopColor) }
      ctx.log("down and back: " + looks.joined(separator: " → ") + "; scroll discards \((stats()["topSampleScrollDiscards"] as? NSNumber)?.intValue ?? -1)")
      ctx.expect(!looks.contains { $0.hasPrefix("✗") }, "Magic never takes the feed's light color", looks.filter { $0.hasPrefix("✗") }.joined(separator: ", "))
      ctx.expect(settled, "at the top again: the header's black", look())
    }

    s.test("unified top bar: a page opened scrolled down isn't sampled until it reaches its top; going back shows what's under the bar",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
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
      try await ctx.waitUntil("page A's black header", timeout: 8) { isBlack(band()) && Self.topSampleIdle(browser) }
      _ = try await browser.evaluateJavaScript("scrollTo(0, 1200); 1")
      try await ctx.waitUntil("A scrolled down", timeout: 3) { browser.state.pageScrolledFromTop }

      // A page never shown before, opened scrolled down (like an anchor): its top isn't sampled until it gets there.
      browser.load(try ctx.fixture("/theme/scroll.html", ["n": "b", "header": "0b2a6f", "start": "1500"]))
      try await ctx.waitUntil("page B is scrolled down", timeout: 8) {
        browser.state.documentURL?.query?.contains("n=b") == true && browser.state.pageScrolledFromTop
      }
      let opened = captures()
      // Negative-assertion soak: verify B stays unsampled for 2.5 s while scrolled away from its top.
      _ = await ctx.poll(timeout: 2.5) { captures() != opened || browser.state.topEdgeSampled }
      ctx.log("B opened scrolled, 2.5 s: \(state()), captures +\(captures() - opened)")
      ctx.expect(captures() == opened && !browser.state.topEdgeSampled, "nothing sampled while B is away from its top", state())
      ctx.expect(Self.isFeed(band()), "B's feed under the bar", state())
      _ = try await browser.evaluateJavaScript("scrollTo(0, 0); 1")
      try await ctx.waitUntil("at its top, B's blue", timeout: 3) { isBlue(band()) }

      // Back to A: what's under the bar there (its feed, its scroll position restored; its header if not), not B's blue.
      var looks: [String] = []
      browser.goBack()
      let deadline = Date().addingTimeInterval(3.5)
      while Date() < deadline {
        let l = state()
        if looks.last != l { looks.append(l) }
        await ctx.sleep(0.01)   // 3.5 s real-time observation window across back navigation
      }
      ctx.log("back to A: " + looks.joined(separator: "\n    → "))
      ctx.expect(browser.state.url?.query?.contains("n=a") == true, "back on A", state())
      let scrolled = (try await browser.evaluateJavaScript("scrollY")).flatMap { Double("\($0)") } ?? 0
      ctx.log("A's scroll position after going back: \(scrolled)")
      ctx.expect(scrolled > 64 ? Self.isFeed(band()) : isBlack(band()), "A's own look, 3.5 s after going back", state())
    }

    s.test("unified top bar: the band fades from one look to the next without showing what's under it",
           requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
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
      try await ctx.waitUntil("the black header", timeout: 8) {
        (band().map { $0.r < 0.15 && $0.b < 0.15 } ?? false) && Self.topSampleIdle(browser)
      }
      _ = try await browser.evaluateJavaScript("document.getElementById('header').style.background = '#0b2a6f'; 1")
      try await ctx.waitUntil("the new look arrives", timeout: 4) { band().map { $0.b > 0.3 } ?? false }
      // Read the band as often as the window can be captured through the fade (0.2 s) and a little after.
      var samples: [E2ECapture.Pixel] = []
      let end = Date().addingTimeInterval(0.45)
      while Date() < end {
        guard let image = ctx.capture(w, "fade-\(samples.count)") else { break }
        let scale = CGFloat(image.width) / w.frame.width
        let page = browser.view.convert(browser.view.bounds, to: nil)
        if let r = E2ERegion(image, NSRect(x: page.midX - 20, y: page.maxY + bandSampleY, width: 40, height: 2), windowHeight: w.frame.height, scale: scale) {
          samples.append(r.mean)
        }
      }
      ctx.log("band through the fade: " + samples.map(\.description).joined(separator: " "))
      ctx.metric("topbar.fade_captures", Double(samples.count), unit: "count")
      ctx.expect(samples.count >= 3, "several reads through the fade", "\(samples.count)")
      // Ends on the blue: within a second (a capture can lag the screen when the system is busy), never stuck.
      var last = samples.last
      _ = await ctx.poll(timeout: 1, interval: 0.05) {
        if last.map({ $0.b > 0x55 }) == true { return true }
        guard let image = ctx.capture(w, "fade-settle") else { return true }
        let scale = CGFloat(image.width) / w.frame.width
        let page = browser.view.convert(browser.view.bounds, to: nil)
        last = E2ERegion(image, NSRect(x: page.midX - 20, y: page.maxY + bandSampleY, width: 40, height: 2), windowHeight: w.frame.height,
                         scale: scale)?.mean
        if let last { samples.append(last) }
        return last.map { $0.b > 0x55 } ?? false
      }
      ctx.log("band through the fade and after: " + samples.map(\.description).joined(separator: " "))
      // Every frame between black (#111111) and the blue (#0b2a6f), never toward the light frame.
      let leaks = samples.filter { $0.r > 0x30 || $0.g > 0x45 || $0.b > 0x80 }
      ctx.expect(leaks.isEmpty, "never lighter than the two looks", leaks.map(\.description).joined(separator: " "))
      ctx.expect(last.map { $0.b > 0x55 } ?? false, "ends on the blue", "\(last?.description ?? "-") (model \(band()?.hex ?? "-"))")
    }

    // A trackpad fling into the page's top rubber-bands, showing the page's background above it while the page already
    // reports offset 0; a capture then took that white. The page's top is measured only once it has settled there.
    s.test("unified top bar timing: a fling into the page's top: nothing is captured while the input lasts, then once",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (browser, tab, w) = try await Self.timingPage(ctx, ["mutate": "0"])
      @MainActor func stat(_ k: String) -> Int { (DewEngineBootstrap.diagnostics(browser)[k] as? NSNumber)?.intValue ?? -1 }
      let page = browser.view.convert(browser.view.bounds, to: nil)
      let point = NSPoint(x: page.midX, y: page.midY)
      let captures = stat("topColorSampleCount"), deferrals = stat("topSampleInputDeferrals")
      // The header changes while momentum from a fling keeps arriving at the top (the page can't move further up).
      _ = try await browser.evaluateJavaScript("document.getElementById('header').style.background = '#0b2a6f'; 1")
      for i in 0..<30 {
        E2EInput.scroll(dy: 6, at: point, in: w, momentum: i == 0 ? 1 : 2)
        await ctx.sleep(0.04)   // paced 25 Hz momentum stream holding input-settle deferral active
      }
      let during = stat("topColorSampleCount") - captures
      ctx.log("during the fling: captures +\(during), input deferrals +\(stat("topSampleInputDeferrals") - deferrals), \(Self.look(tab))")
      ctx.expect(during == 0, "nothing captured while the fling's input lasts", "+\(during)")
      ctx.expect(stat("topSampleInputDeferrals") > deferrals, "the engine saw the input (and waited for it)")
      ctx.expect(Self.isBlack(Self.band(tab)), "the band keeps the header's black meanwhile", Self.look(tab))
      E2EInput.scroll(dy: 0, at: point, in: w, momentum: 3)
      let blue = await ctx.poll(timeout: 3) { Self.isBlue(Self.band(tab)) }
      ctx.log("after the fling: captures +\(stat("topColorSampleCount") - captures), \(Self.look(tab))")
      ctx.expect(blue, "once the input is quiet, the header's new blue", Self.look(tab))
      ctx.expect(stat("topColorSampleCount") - captures == 1, "one capture", "+\(stat("topColorSampleCount") - captures)")
    }

    s.test("unified top bar timing: back at the top with nothing changed there, no capture; a 1 px rest is the top",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (browser, tab, _) = try await Self.timingPage(ctx, ["mutate": "0"])
      @MainActor func stat(_ k: String) -> Int { (DewEngineBootstrap.diagnostics(browser)[k] as? NSNumber)?.intValue ?? -1 }
      let captures = stat("topColorSampleCount"), reuses = stat("topSampleReuses")
      _ = try await browser.evaluateJavaScript("scrollTo(0, 1500); 1")
      try await ctx.waitUntil("away from the top", timeout: 3) {
        browser.state.pageScrolledFromTop && Self.scrollSettled(browser)
      }
      _ = try await browser.evaluateJavaScript("scrollTo(0, 1); 1")
      try await ctx.waitUntil("1 px down counts as the top", timeout: 3) {
        !browser.state.pageScrolledFromTop && Self.scrollSettled(browser) && stat("topSampleReuses") > reuses
      }
      // Negative-assertion soak: verify no capture fires past the 1 s rate window after reusing the top look.
      _ = await ctx.poll(timeout: 1.5) { stat("topColorSampleCount") != captures || !Self.isBlack(Self.band(tab)) }
      ctx.log("back at the top: captures +\(stat("topColorSampleCount") - captures), reuses +\(stat("topSampleReuses") - reuses)")
      ctx.expect(stat("topColorSampleCount") == captures, "no capture: what's there is unchanged",
                 "+\(stat("topColorSampleCount") - captures)")
      ctx.expect(stat("topSampleReuses") > reuses, "the shown look stands")
      ctx.expect(Self.isBlack(Self.band(tab)), "black throughout", Self.look(tab))
      // Changed at the 1 px rest: measured there.
      _ = try await browser.evaluateJavaScript("document.getElementById('header').style.background = '#0b2a6f'; 1")
      let blue = await ctx.poll(timeout: 3) { Self.isBlue(Self.band(tab)) }
      ctx.expect(blue, "a change at the 1 px rest is measured", Self.look(tab))
    }

    s.test("unified top bar timing: an image at the page's top is verified on getting back and every 5 s at the top",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (browser, _, _) = try await Self.timingPage(ctx, ["mutate": "0", "img": "1"])
      @MainActor func captures() -> Int { (DewEngineBootstrap.diagnostics(browser)["topColorSampleCount"] as? NSNumber)?.intValue ?? -1 }
      let before = captures()
      _ = try await browser.evaluateJavaScript("scrollTo(0, 1500); 1")
      try await ctx.waitUntil("away from the top", timeout: 3) {
        browser.state.pageScrolledFromTop && Self.scrollSettled(browser)
      }
      _ = try await browser.evaluateJavaScript("scrollTo(0, 0); 1")
      let verified = await ctx.poll(timeout: 3) { captures() > before }
      ctx.expect(verified, "verified once back at the top (an image's pixels can change without its styles)")
      let after = captures()
      await ctx.sleep(11)   // real-timer window spanning two 5 s periodic image verification intervals
      ctx.log("11 s idle at the top: captures +\(captures() - after)")
      ctx.expect((1...3).contains(captures() - after), "verified every 5 s while shown at the top", "+\(captures() - after)")
    }

    s.test("unified top bar timing: hovering the header restyles it; the band follows once the pointer has crossed",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (browser, tab, w) = try await Self.timingPage(ctx, ["mutate": "0", "hover": "1"])
      let page = browser.view.convert(browser.view.bounds, to: nil)
      // `hover` moves the real cursor too: a posted move alone doesn't hover the page (AppKit re-checks the cursor).
      await E2EInput.hover(to: NSPoint(x: page.midX, y: page.maxY - 30), in: w)
      let blue = await ctx.poll(timeout: 3) { Self.isBlue(Self.band(tab)) }
      if !blue {
        let hovered = try await browser.evaluateJavaScript("document.getElementById('header').matches(':hover') + ' ' + getComputedStyle(document.getElementById('header')).backgroundColor")
        let stats = DewEngineBootstrap.diagnostics(browser)
        ctx.log("not blue: header hovered/bg \(hovered ?? "?"), reports \(stats["pageColorReportCount"] ?? "-"), captures \(stats["topColorSampleCount"] ?? "-"), wanted \(stats["topSampleWanted"] ?? "-"), settled \(stats["pageScrollSettled"] ?? "-"), window key \(w.isKeyWindow)")
      }
      ctx.expect(blue, "the header's hover blue", Self.look(tab))
      await E2EInput.hover(to: NSPoint(x: page.midX, y: page.midY), in: w)
      let black = await ctx.poll(timeout: 3) { Self.isBlack(Self.band(tab)) }
      ctx.expect(black, "black again when the pointer leaves", Self.look(tab))
    }

    s.test("unified top bar timing: an app scrolling in a full-window element shows what's under the bar while scrolled",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (browser, tab, w) = try await Self.timingPage(ctx, ["mutate": "0", "app": "1"])
      @MainActor func captures() -> Int { (DewEngineBootstrap.diagnostics(browser)["topColorSampleCount"] as? NSNumber)?.intValue ?? -1 }
      _ = try await browser.evaluateJavaScript("document.getElementById('app').scrollTop = 1500; 1")
      try await ctx.waitUntil("the app's scroller left the top", timeout: 3) { browser.state.pageScrolledFromTop }
      try await ctx.waitUntil("the band takes the feed under the bar", timeout: 2) {
        Self.isFeed(Self.band(tab)) && Self.scrollSettled(browser)
      }
      // Settled down there, then the page changes (a feed loading more): still away from the top, nothing captured.
      let settled = captures()
      _ = try await browser.evaluateJavaScript("document.getElementById('feed').appendChild(document.createElement('div')); 1")
      _ = await ctx.poll(timeout: 1.2) { !browser.state.pageScrolledFromTop || captures() != settled }
      ctx.expect(browser.state.pageScrolledFromTop && captures() == settled, "a change after settling down there keeps it away from the top",
                 "scrolled \(browser.state.pageScrolledFromTop), captures +\(captures() - settled)")
      // The window resized while the app is scrolled (no scroll since): still away from its top (soak past width settle).
      let frame = w.frame
      var wider = frame
      wider.size.width -= 80
      w.setFrame(wider, display: true)
      _ = await ctx.poll(timeout: 1.5) { !browser.state.pageScrolledFromTop || !Self.isFeed(Self.band(tab)) }
      w.setFrame(frame, display: true)
      _ = await ctx.poll(timeout: 1.5) { !browser.state.pageScrolledFromTop || !Self.isFeed(Self.band(tab)) }
      ctx.expect(browser.state.pageScrolledFromTop && Self.isFeed(Self.band(tab)), "a resize while scrolled keeps it away from the top",
                 "scrolled \(browser.state.pageScrolledFromTop), \(Self.look(tab))")
      // An overlay covers the top for a while (a dialog), then goes, the app still scrolled: still away from its top.
      _ = try await browser.evaluateJavaScript("""
        const o = document.createElement('div'); o.id = 'overlay'; o.style.cssText = 'position:fixed;inset:0;background:rgba(0,0,0,.4);z-index:5';
        document.body.appendChild(o); 1
        """)
      let dimmed = await ctx.poll(timeout: 1.5) { Self.band(tab).map { $0.r > 0.5 && $0.r < 0.65 } ?? false }
      ctx.expect(dimmed, "the overlay over the feed: the band dims with it", Self.look(tab))
      _ = try await browser.evaluateJavaScript("document.getElementById('overlay').remove(); 1")
      try await ctx.waitUntil("feed returns once overlay is removed", timeout: 2) { Self.isFeed(Self.band(tab)) }
      _ = await ctx.poll(timeout: 1.5) { !browser.state.pageScrolledFromTop || !Self.isFeed(Self.band(tab)) }
      ctx.expect(browser.state.pageScrolledFromTop && Self.isFeed(Self.band(tab)), "an overlay come and gone keeps it away from the top",
                 "scrolled \(browser.state.pageScrolledFromTop), \(Self.look(tab))")
      let away = captures()
      _ = try await browser.evaluateJavaScript("document.getElementById('header').style.background = '#0b2a6f'; 1")
      _ = await ctx.poll(timeout: 1.5) { captures() != away || !Self.isFeed(Self.band(tab)) }
      ctx.expect(captures() == away && Self.isFeed(Self.band(tab)), "nothing captured while the app is scrolled", Self.look(tab))
      _ = try await browser.evaluateJavaScript("document.getElementById('app').scrollTop = 0; 1")
      let blue = await ctx.poll(timeout: 3) { Self.isBlue(Self.band(tab)) }
      ctx.expect(blue, "back at its top: the header's new blue", Self.look(tab))
    }

    // As the page scrolls and its header changes color or goes away, the bar adapts during the scroll. Scroll input
    // the whole way: each color arrives as it passes
    // under the bar, before the input ends, without a capture; back at the top, the top's look (never the overscroll).
    // Precise wheel deltas every 16 ms (gesture-phased synthetic events don't move a page here).
    s.test("unified top bar timing: scrolling, the band takes each color as it passes under the bar, before the scroll ends",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (browser, tab, w) = try await Self.timingPage(ctx, ["mutate": "0", "sections": "1"])
      @MainActor func captures() -> Int { (DewEngineBootstrap.diagnostics(browser)["topColorSampleCount"] as? NSNumber)?.intValue ?? -1 }
      let page = browser.view.convert(browser.view.bounds, to: nil)
      let point = NSPoint(x: page.midX, y: page.midY)
      let before = captures()
      var looks: [String] = []
      // Down 1,200 px over about 1.6 s: the header (64 px), the dark section (600 px), the feed.
      var purpleAt: Int?, feedAt: Int?
      let steps = 100
      for i in 0..<steps {
        E2EInput.scroll(dy: -12, at: point, in: w)
        await ctx.sleep(0.016)   // 60 Hz real-time scroll pacing
        let band = Self.band(tab)
        if purpleAt == nil, Self.isPurple(band) { purpleAt = i }
        if feedAt == nil, Self.isFeed(band) { feedAt = i }
        if looks.last != Self.look(tab) { looks.append(Self.look(tab)) }
      }
      let during = captures() - before
      let down = (try await browser.evaluateJavaScript("scrollY")).flatMap { Double("\($0)") } ?? 0
      ctx.log("down to \(down): " + looks.joined(separator: " → ") + "; section at step \(purpleAt ?? -1), feed at \(feedAt ?? -1) of \(steps)")
      ctx.expect(down > 700, "scrolled past the section", "\(down)")
      ctx.expect(purpleAt != nil, "the dark section's color while it was under the bar", looks.joined(separator: " → "))
      ctx.expect(feedAt.map { $0 < steps - 1 } ?? false, "the feed's color before the scroll ended", looks.joined(separator: " → "))
      ctx.expect(during == 0, "nothing captured while scrolling", "+\(during)")
      try await ctx.waitUntil("downward scroll settled", timeout: 3) { Self.scrollSettled(browser) }
      // And back up past the top (the page rubber-bands, showing its background above the header): the section's color,
      // then the header's black, before the input ends; never the feed's light color once at the top.
      looks = []
      var blackAt: Int?
      var lightAtTop = false
      purpleAt = nil
      for i in 0..<steps {
        E2EInput.scroll(dy: 16, at: point, in: w)
        await ctx.sleep(0.016)   // 60 Hz real-time scroll pacing
        let band = Self.band(tab)
        if purpleAt == nil, Self.isPurple(band) { purpleAt = i }
        if blackAt == nil, Self.isBlack(band) { blackAt = i }
        if !browser.state.pageScrolledFromTop, !Self.isBlack(band) { lightAtTop = true }
        if looks.last != Self.look(tab) { looks.append(Self.look(tab)) }
      }
      ctx.log("up: " + looks.joined(separator: " → ") + "; section at step \(purpleAt ?? -1), header at \(blackAt ?? -1) of \(steps)")
      ctx.expect(purpleAt != nil, "the dark section's color on the way up", looks.joined(separator: " → "))
      ctx.expect(blackAt.map { $0 < steps - 1 } ?? false, "the header's black before the scroll ended", looks.joined(separator: " → "))
      ctx.expect(!lightAtTop, "at the top, only the header's black", looks.joined(separator: " → "))
      try await ctx.waitUntil("upward scroll settled at the top", timeout: 3) {
        !browser.state.pageScrolledFromTop && Self.topSampleIdle(browser)
      }
      _ = await ctx.poll(timeout: 1.0) { !Self.isBlack(Self.band(tab)) }
      ctx.expect(Self.isBlack(Self.band(tab)), "settled at the top: the header's black", Self.look(tab))
    }

    s.test("unified top bar timing: a sticky header that changes color as the page scrolls: the band follows it",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (browser, tab, _) = try await Self.timingPage(ctx, ["mutate": "0", "sticky": "1"])
      _ = try await browser.evaluateJavaScript("scrollTo(0, 50); 1")
      // Negative-assertion soak: 50 px down, header stays black across scroll settle.
      _ = await ctx.poll(timeout: 0.6) { !Self.isBlack(Self.band(tab)) }
      ctx.expect(Self.isBlack(Self.band(tab)), "50 px down, the header still black: the top's look", Self.look(tab))
      _ = try await browser.evaluateJavaScript("scrollTo(0, 800); 1")
      let yellow = await ctx.poll(timeout: 1.5) { Self.isYellow(Self.band(tab)) }
      ctx.expect(yellow, "the header turned yellow under the bar: the band too", Self.look(tab))
      ctx.expect(Self.isBlack(browser.state.pageTopColor), "Magic keeps the top's black", browser.state.pageTopColor?.hex ?? "nil")
      _ = try await browser.evaluateJavaScript("scrollTo(0, 0); 1")
      let black = await ctx.poll(timeout: 2) { Self.isBlack(Self.band(tab)) }
      ctx.expect(black, "back at the top: black", Self.look(tab))
    }

    s.test("unified top bar timing: a header painted by generated content changes color: the band follows",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      for (query, change, label) in [(["mutate": "0", "pseudo": "1"], "document.getElementById('header').classList.add('blue')", "the header's ::before"),
                                     (["mutate": "0", "bodypseudo": "1"], "document.body.classList.add('blue')", "body's ::before")] {
        let (browser, tab, _) = try await Self.timingPage(ctx, query)
        _ = try await browser.evaluateJavaScript("\(change); 1")
        let blue = await ctx.poll(timeout: 3) { Self.isBlue(Self.band(tab)) }
        ctx.expect(blue, "\(label): its new blue (its paint is part of what's compared)", Self.look(tab))
      }
      // Generated content moved off the top (its geometry is compared too, by position, margin or rotation): the page's
      // light background shows there.
      for move in ["top:-64px", "margin-top:64px", "transform-origin:0 0;rotate:180deg"] {
        let (browser, tab, _) = try await Self.timingPage(ctx, ["mutate": "0", "bodypseudo": "1"])
        _ = try await browser.evaluateJavaScript("document.head.appendChild(Object.assign(document.createElement('style'), { textContent: 'body.off::before{\(move)}' })); document.body.classList.add('off'); 1")
        let moved = await ctx.poll(timeout: 3) { Self.band(tab).map { $0.r > 0.8 && $0.g > 0.8 && $0.b > 0.8 } ?? false }
        ctx.expect(moved, "body's ::before moved off the top (\(move)): the page's light background there", Self.look(tab))
      }
    }

    s.test("unified top bar timing: a header that keeps changing is measured as it goes, at the capture limit",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (browser, tab, _) = try await Self.timingPage(ctx, ["mutate": "0"])
      @MainActor func captures() -> Int { (DewEngineBootstrap.diagnostics(browser)["topColorSampleCount"] as? NSNumber)?.intValue ?? -1 }
      let before = captures()
      // A new color every 80 ms (an animated header): waiting for it to be still would never end.
      _ = try await browser.evaluateJavaScript("""
        let t = 0; window.__churn = setInterval(() => { document.getElementById('header').style.background = `hsl(${(++t * 23) % 360} 70% 35%)`; }, 80); 1
        """)
      var looks = Set<String>()
      let end = Date().addingTimeInterval(4)
      while Date() < end { looks.insert(Self.look(tab)); await ctx.sleep(0.1) }   // 4 s real-timer capture-rate window
      _ = try await browser.evaluateJavaScript("clearInterval(window.__churn); 1")
      let made = captures() - before
      ctx.log("4 s of a changing header: captures +\(made), \(looks.count) looks")
      ctx.expect((2...5).contains(made), "measured as it goes, at most once a second", "+\(made)")
      ctx.expect(looks.count >= 3, "the band follows (not stuck on the first color)", "\(looks.count) looks")
      // Two colors alternating fast, then it stops: the band ends on the color it stopped on (a capture amid the
      // changes is never reused for a look its signature doesn't describe).
      for final in ["#0b2a6f", "#111111"] {
        _ = try await browser.evaluateJavaScript("""
          (() => {
            let u = 0; const h = document.getElementById('header');
            window.__flip = setInterval(() => { h.style.background = (++u % 2) ? '#0b2a6f' : '#111111'; }, 70);
            setTimeout(() => { clearInterval(window.__flip); h.style.background = '\(final)'; }, 3000); return 1;
          })()
          """)
        await ctx.sleep(3)   // real-timer wait for the 3000 ms page setTimeout to end the alternation
        let settled = await ctx.poll(timeout: 4) { final == "#0b2a6f" ? Self.isBlue(Self.band(tab)) : Self.isBlack(Self.band(tab)) }
        ctx.expect(settled, "stopped on \(final): the band ends there", Self.look(tab))
      }
      // From a static, reusable look: two colors alternating in step with the observer's reports (which can then see the
      // same one each time): still measured as it goes.
      do {  // on a page of its own, shown last
        let (browser2, _, _) = try await Self.timingPage(ctx, ["mutate": "0"])
        @MainActor func captures2() -> Int { (DewEngineBootstrap.diagnostics(browser2)["topColorSampleCount"] as? NSNumber)?.intValue ?? -1 }
        let start = captures2()
        _ = try await browser2.evaluateJavaScript("""
          (() => { let u = 0; const h = document.getElementById('header');
            window.__flip = setInterval(() => { h.style.background = (++u % 2) ? '#0b2a6f' : '#111111'; }, 125); return 1; })()
          """)
        await ctx.sleep(3.5)   // 3.5 s real-timer window for alternating-in-step periodic captures
        let during = captures2() - start
        _ = try await browser2.evaluateJavaScript("clearInterval(window.__flip); 1")
        ctx.expect(during >= 2, "alternating in step with the reports: still measured as it goes", "+\(during)")
      }
    }

    s.test("unified top bar: a hard split, detail along the top or a light-to-dark ramp keep a flat band",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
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
        try await ctx.waitUntil("\(kind): the new page's top is analyzed", timeout: 8) {
          browser.state.documentURL?.query?.contains("kind=\(kind)") == true && Self.topSampleIdle(browser)
        }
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
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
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
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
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
          await ctx.sleep(0.06)   // live-resize cadence keeping width-settle timer deferred
        }
      }
      // As narrow as the window goes, and room to widen it by 360 pt.
      let screen = try ctx.unwrap(w.screen?.visibleFrame, "screen")
      var narrow = w.frame
      narrow.size.width = max(w.minSize.width, 400)
      narrow.origin.x = screen.minX
      w.setFrame(narrow, display: true)
      try await self.windowAtRest(ctx, "narrow window settled", in: w)
      if w.frame.maxX + 360 > screen.maxX { try ctx.skip("no room on this screen to widen the window by 360 pt") }
      let narrowPage = pageWidth()
      // Flat up to 40 CSS px past the narrow page's right edge, then a ramp: one color now, a gradient 360 pt wider.
      browser.load(try ctx.fixture("/theme/gradient.html", ["kind": "wide", "flat": "\(Int(narrowPage) + 40)", "to": "\(Int(narrowPage) + 240)"]))
      try await ctx.waitForJS(browser, "document.documentElement.dataset.kind === 'wide' && window.__ready === true", timeout: 10)
      ctx.log("narrow page \(narrowPage) pt")
      let flat = await ctx.poll(timeout: 6) { isFlatHeader() && Self.topSampleIdle(browser) }
      ctx.log("narrow: \(look())")
      try ctx.require(flat, "a narrow page's top is one color", look())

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
        // Negative-assertion soak: verify no extra captures fire after the single post-settle measurement.
        _ = await ctx.poll(timeout: 1.5) { captures() - before > 2 }
        let settled = captures() - before
        ctx.metric("topbar.captures_after_settling", Double(settled), unit: "count")
        ctx.expect(settled >= 1 && settled <= 2, "\(label): one capture after it settles", "\(settled)")
      }
      try await check("wider: the ramp comes into view", expectGradient: true) { await drag(by: 360) }
      // Zoomed in, the same page is narrower in CSS px: the ramp leaves the view without any width change.
      try await check("zoomed to 175 %", expectGradient: false) {
        browser.setZoomLevel(log(1.75) / log(1.2))
        await ctx.sleep(0.1)   // brief window before zoom-settle timer to verify no immediate capture
      }
      try await check("zoomed back", expectGradient: true) {
        browser.setZoomLevel(0)
        await ctx.sleep(0.1)   // brief window before zoom-settle timer to verify no immediate capture
      }
      try await check("narrower again", expectGradient: false) { await drag(by: -360) }
    }

    // Found: after the first navigation there was no back button, and a page with both a previous
    // and a next page showed only one of them.
    s.test("top bar: back after the first navigation; back and forward together in the middle of the history",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "History", tree: [("t", [])], urls: [try ctx.fixture("/theme/red.html")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let browser = try await ctx.readyBrowser(d, w, tabID)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      @MainActor func enabled(_ id: String) -> Bool {
        E2EViewFrames.frame(id, in: w) != nil && SettingsStills.view(id, in: w)?.isAccessibilityEnabled() == true
      }
      @MainActor func buttons() -> (back: NSRect?, forward: NSRect?, backEnabled: Bool, forwardEnabled: Bool) {
        (E2EViewFrames.frame("topbar.back", in: w), E2EViewFrames.frame("topbar.forward", in: w),
         enabled("topbar.back"), enabled("topbar.forward"))
      }
      @MainActor func describe(_ b: (back: NSRect?, forward: NSRect?, backEnabled: Bool, forwardEnabled: Bool)) -> String {
        "back \(b.back.map(NSStringFromRect) ?? "none") (en=\(b.backEnabled)), forward \(b.forward.map(NSStringFromRect) ?? "none") (en=\(b.forwardEnabled)); state back=\(tab.liveState.canGoBack) forward=\(tab.liveState.canGoForward)"
      }
      ctx.expect(buttons().back != nil && buttons().forward != nil && !buttons().backEnabled && !buttons().forwardEnabled,
                 "a fresh page: steady back / forward both disabled", describe(buttons()))

      // Same-document navigations (pushState, as GitHub / YouTube / Linear do) and their history.back() never load, so
      // Chromium's loading-state callback doesn't run (so back / forward can't come from it).
      _ = try await browser.evaluateJavaScript("history.pushState({}, '', '/theme/red.html?step=2')")
      try await ctx.waitUntil("back enabled after a same-document navigation", timeout: 3) {
        tab.liveState.canGoBack && buttons().backEnabled
      }
      ctx.log("after pushState: \(describe(buttons()))")
      ctx.expect(!buttons().forwardEnabled, "forward disabled after pushState", describe(buttons()))
      _ = try await browser.evaluateJavaScript("history.back()")
      try await ctx.waitUntil("forward enabled alone after a same-document back", timeout: 3) {
        !tab.liveState.canGoBack && tab.liveState.canGoForward && !buttons().backEnabled && buttons().forwardEnabled
      }
      ctx.log("after history.back(): \(describe(buttons()))")

      // Real pages are usually still loading when the next page commits (and a slow one keeps loading after it). Chromium
      // reports back / forward only when loading starts or stops: read from there they'd lag until the load ends. The
      // streaming page commits at once and loads for 4 s (no-store: going back reloads it rather than using the cache).
      let slow = try ctx.fixture("/slow-body", ["ms": "4000", "chunks": "8"])
      browser.load(slow)
      try await ctx.waitUntil("back enabled alone while the first navigation's page is still loading", timeout: 2) {
        tab.liveState.isLoading && browser.state.url?.path == "/slow-body" && tab.liveState.canGoBack && !tab.liveState.canGoForward
          && buttons().backEnabled && !buttons().forwardEnabled
      }
      ctx.log("first navigation, page still loading: \(describe(buttons()))")
      ctx.expect((buttons().back?.width ?? 0) >= 20, "back is full size", describe(buttons()))
      ctx.capture(w, "back-only")
      try await ctx.waitUntil("the streaming page finished", timeout: 10) { !tab.liveState.isLoading }

      // Back to it: Chromium restores it from the back-forward cache (no load at all) …
      try await ctx.loadFixture(browser, "/theme/blue.html")
      browser.goBack()
      try await ctx.waitUntil("back and forward both enabled on a page restored from the back-forward cache", timeout: 2) {
        browser.state.url?.path == "/slow-body" && tab.liveState.canGoBack && tab.liveState.canGoForward
          && buttons().backEnabled && buttons().forwardEnabled
      }
      ctx.log("back to a cached page (\(tab.liveState.isLoading ? "loading" : "not loading")): \(describe(buttons()))")
      try await self.windowAtRest(ctx, "back and forward buttons settled", in: w)
      let both = buttons()
      ctx.capture(w, "back-and-forward")
      let back = try ctx.unwrap(both.back, "back"), forward = try ctx.unwrap(both.forward, "forward")
      ctx.expect(back.width >= 20 && forward.width >= 20, "both full size", describe(both))
      ctx.expect(back.maxX <= forward.minX + 5, "side by side, back first", describe(both))

      // A new page opened from the middle of the history disables forward as soon as it commits, not when it has loaded.
      browser.load(try ctx.fixture("/slow-body", ["ms": "4000", "chunks": "8", "n": "2"]))
      try await ctx.waitUntil("forward disables as soon as a new page commits in the middle of the history", timeout: 2) {
        tab.liveState.isLoading && browser.state.url?.query?.contains("n=2") == true && tab.liveState.canGoBack
          && !tab.liveState.canGoForward && buttons().backEnabled && !buttons().forwardEnabled
      }
      ctx.log("new page from the middle, still loading: \(describe(buttons()))")

      // A page opened from this one (as a link's new page) whose first page moves on by itself (a script, no click):
      // Chromium skips that entry, so with nothing else behind it there, Back closes the page for its opener, as for a
      // page with no history.
      let child = try ctx.unwrap(app.actions.createTab(in: tab.workspace, url: try ctx.fixture("/back/moves", ["to": "/theme/blue.html"]),
                                                       switchToTab: true, parent: tab), "a page opened from it")
      child.liveState.opener = tab  // as a link opened in a new page sets it (`TabRuntime`)
      try await ctx.waitUntil("it moved on by itself", timeout: 15) {
        app.runtime.browser(for: child)?.state.url?.path == "/theme/blue.html" && app.runtime.browser(for: child)?.state.isLoading == false
      }
      try await ctx.waitUntil("its back shows", timeout: 5) { app.mainPaneTab?.id == child.id && enabled("topbar.back") }
      app.runtime.goBack(child)  // what the button runs (it takes no first click, so none in a background run)
      try await ctx.waitUntil("Back closed it for its opener", timeout: 5) {
        app.library.tab(withID: child.id) == nil || child.liveState.pendingDeletion
      }
      ctx.expectEqual(app.mainPaneTab?.id, tab.id, "its opener is the page in front again")
    }

    // In split screen the side page gets its own row — back / forward and its title pill — and the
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
          await ctx.sleep(0.016)   // 60 Hz frame-sampling window across the ~0.3 s panel transition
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
      @MainActor func enabled(_ id: String) -> Bool {
        frame(id) != nil && SettingsStills.view(id, in: w)?.isAccessibilityEnabled() == true
      }
      try await ctx.waitUntil("the side row has enabled back", timeout: 5) { side.liveState.canGoBack && enabled("topbar.side.back") }
      try await self.windowAtRest(ctx, "side back row settled", in: w)
      let sidePage = sideBrowser.view.convert(sideBrowser.view.bounds, to: nil)
      let mainPage = mainBrowser.view.convert(mainBrowser.view.bounds, to: nil)
      let sideBack = try ctx.unwrap(frame("topbar.side.back"), "side back")
      let split = try ctx.unwrap(frame("topbar.splitScreen"), "split screen button")
      ctx.log("main page \(NSStringFromRect(mainPage)), side page \(NSStringFromRect(sidePage)), side back \(NSStringFromRect(sideBack)), split button \(NSStringFromRect(split)), main back \(frame("topbar.back").map(NSStringFromRect) ?? "none")")
      ctx.expect(sideBack.minX >= sidePage.minX - 1 && sideBack.maxX <= sidePage.maxX, "the side page's back is on the side card", NSStringFromRect(sideBack))
      ctx.expect(!enabled("topbar.back"), "the main page (no history) keeps back disabled", frame("topbar.back").map(NSStringFromRect) ?? "")
      ctx.expect(split.minX >= sidePage.minX && split.maxX <= sidePage.maxX, "the right-hand buttons are on the side card", NSStringFromRect(split))
      ctx.expect(split.minX >= sideBack.maxX, "after the side page's back / forward", NSStringFromRect(split))
      ctx.capture(w, "split-side-row")

      // The side row's back navigates the side page, not the main one.
      await E2EInput.click(at: NSPoint(x: sideBack.midX, y: sideBack.midY), in: w)
      try await ctx.waitForJS(sideBrowser, "location.pathname === '/theme/blue.html' && window.__ready === true", timeout: 10)
      try await ctx.waitUntil("the side row now has enabled forward and disabled back", timeout: 5) {
        side.liveState.canGoForward && !side.liveState.canGoBack && enabled("topbar.side.forward") && !enabled("topbar.side.back")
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

    // A private page's Incognito tag is its hat alone at every width; resting on it grows it to "Incognito" over the
    // address, which stays where it is (`IncognitoTag.setExpanded`, driven here: a background run has no pointer to rest).
    s.test("top bar: a private page's Incognito tag is its hat at every width, and grown it shows Incognito over the address without moving it",
           timeout: 60, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let frame = w.frame
      let sidebarLayout = E2ESidebarLayout(app.layout)
      let showsURL = app.preferences.showURLInTitleBar
      let page = try await ctx.workspace(d, "Incognito hat", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let ws = try ctx.unwrap(UUID(uuidString: page.ws).flatMap { app.library.workspace(withID: $0) }, "workspace")
      let tabID = try ctx.unwrap(page["a"], "tab")
      defer {
        app.preferences.showURLInTitleBar = showsURL
        w.setFrame(frame, display: true)
        sidebarLayout.restore(app.layout)
      }
      ctx.onCleanup { app.actions.editWorkspace(ws, isPrivate: false, userInitiated: false) }
      try await ctx.clickSettledRow(d, w, tabID)
      app.actions.editWorkspace(ws, isPrivate: true, userInitiated: false)
      // The address left-aligned, so it starts just after the tag and the grown tag lies over it.
      app.preferences.showURLInTitleBar = true
      app.layout.leftPanelFloatingEnabled = true
      app.layout.showLeftPanel = false
      try await ctx.waitUntil("the Incognito tag shows", timeout: 5) { E2EViewFrames.frame("topbar.incognitoTag", in: w) != nil }
      let widest = min(1400, ((w.screen?.visibleFrame.width ?? 1200) / 10).rounded(.down) * 10)
      for width in [widest, 1000, 800, 650] {
        w.setFrame(NSRect(x: frame.minX, y: frame.minY, width: width, height: frame.height), display: true)
        try await self.windowAtRest(ctx, "window resized to \(Int(width)) pt", in: w)
        let tag = E2EViewFrames.frame("topbar.incognitoTag", in: w)
        ctx.expect(tag.map { abs($0.width - IncognitoTag.width) < 0.5 } == true, "at \(Int(width)) pt the tag is its hat",
                   tag.map { "\($0.width) pt" } ?? "not shown")
      }
      w.setFrame(NSRect(x: frame.minX, y: frame.minY, width: 1000, height: frame.height), display: true)
      try await self.windowAtRest(ctx, "window at 1000 pt settled", in: w)
      // The anchor is a probe inside the tag.
      let tag = try ctx.unwrap(E2EViewFrames.tagged("topbar.incognitoTag", in: w)?.view.superview as? IncognitoTag, "the Incognito tag")
      let titleID = "topbar.title.\(tabID)"
      let title = try ctx.unwrap(E2EViewFrames.frame(titleID, in: w), "the title")
      let film = E2EVideoRecorder.isRequested
        ? E2EWindowFilm(window: w, directory: ctx.artifactDirectory.appendingPathComponent("incognito-word-film"), fps: 60, seconds: 6)
        : nil
      ctx.capture(w, "incognito-hat")
      if film != nil { await ctx.sleep(0.5) }   // film pacing hold before expand
      tag.setExpanded(true)
      try await ctx.waitUntil("the tag grew", timeout: 2) {
        E2EViewFrames.frame("topbar.incognitoTag", in: w).map { abs($0.width - IncognitoTag.expandedWidth) < 0.5 } == true
      }
      try await self.waitViewAtRest(ctx, "grown Incognito tag settled") { tag }
      let grown = try ctx.unwrap(E2EViewFrames.frame("topbar.incognitoTag", in: w), "the grown tag")
      ctx.capture(w, "incognito-word")
      ctx.expect(grown.maxX > title.minX, "the grown tag lies over the address", "tag to \(grown.maxX), address from \(title.minX)")
      ctx.expectEqual(E2EViewFrames.frame(titleID, in: w), title, "the address doesn't move as the tag grows")
      if film != nil { await ctx.sleep(0.5) }   // film pacing hold while expanded
      tag.setExpanded(false)
      try await ctx.waitUntil("back to its hat", timeout: 2) {
        E2EViewFrames.frame("topbar.incognitoTag", in: w).map { abs($0.width - IncognitoTag.width) < 0.5 } == true
      }
      try await self.waitViewAtRest(ctx, "collapsed Incognito tag settled") { tag }
      if film != nil { await ctx.sleep(0.5) }   // film pacing hold after collapse
      ctx.expectEqual(E2EViewFrames.frame(titleID, in: w), title, "nor as it goes back")
      if let film { ctx.log("FILM incognito-word: \(try await film.finish()) frames") }
    }

    // The real pointer on a private page's Incognito tag (in front: the tag's tracking area and the app's event monitor).
    // Resting past the wait (`DewToolTipTiming` `.reveal`) grows it; leaving it, a click (which reaches the address under
    // it), a key and a scroll each put it back.
    s.test("top bar: resting the pointer on a private page's Incognito tag shows its word after the wait; leaving, a click, a key or a scroll puts it back",
           timeout: 90, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let frame = w.frame
      let sidebarLayout = E2ESidebarLayout(app.layout)
      let showsURL = app.preferences.showURLInTitleBar
      let page = try await ctx.workspace(d, "Incognito rest", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let ws = try ctx.unwrap(UUID(uuidString: page.ws).flatMap { app.library.workspace(withID: $0) }, "workspace")
      defer {
        app.preferences.showURLInTitleBar = showsURL
        w.setFrame(frame, display: true)
        sidebarLayout.restore(app.layout)
      }
      ctx.onCleanup { app.actions.editWorkspace(ws, isPrivate: false, userInitiated: false) }
      try await ctx.clickSettledRow(d, w, try ctx.unwrap(page["a"], "tab"))
      app.actions.editWorkspace(ws, isPrivate: true, userInitiated: false)
      app.preferences.showURLInTitleBar = true
      app.layout.leftPanelFloatingEnabled = true
      app.layout.showLeftPanel = false
      w.setFrame(NSRect(x: frame.minX, y: frame.minY, width: 1000, height: frame.height), display: true)
      try await ctx.waitUntil("the Incognito tag shows", timeout: 5) { E2EViewFrames.frame("topbar.incognitoTag", in: w) != nil }
      try await self.windowAtRest(ctx, "Incognito tag settled", in: w)
      let hat = try ctx.unwrap(E2EViewFrames.frame("topbar.incognitoTag", in: w), "the tag")
      let onHat = NSPoint(x: hat.midX, y: hat.midY)
      let content = try ctx.unwrap(w.contentView?.bounds, "the window's content")
      let away = NSPoint(x: content.midX, y: content.midY)
      @MainActor func grown() -> Bool { (E2EViewFrames.frame("topbar.incognitoTag", in: w)?.width ?? 0) > IncognitoTag.width + 20 }
      @MainActor func barOpen() -> Bool { NSApp.windows.contains { E2EViewFrames.frame("commandBar.panel", in: $0) != nil } }
      let wait = DewToolTipTiming().delay(for: .reveal, reduceHints: DewToolTipCenter.shared.reduceHints, now: 0)
      let film = E2EVideoRecorder.isRequested
        ? E2EWindowFilm(window: w, directory: ctx.artifactDirectory.appendingPathComponent("incognito-rest-film"), fps: 60, seconds: 30)
        : nil
      /// The pointer comes onto the hat from the page and rests there: the word shows once the wait is over, not before.
      @MainActor func rest(_ label: String) async throws {
        await E2EInput.hover(to: away, in: w)
        try await ctx.waitUntil("\(label): collapsed before rest", timeout: 2) { !grown() }
        try await self.taggedAtRest(ctx, "topbar.incognitoTag", "\(label): hat settled before rest", in: w)
        let start = ProcessInfo.processInfo.systemUptime
        await E2EInput.hover(to: onHat, in: w)
        await ctx.sleep(wait / 2)   // real-timer hover-intent check halfway through reveal delay
        ctx.expect(!grown(), "\(label): not grown halfway through the wait")
        try await ctx.waitUntil("\(label): grown after resting", timeout: wait + 2) { grown() }
        let took = ProcessInfo.processInfo.systemUptime - start
        ctx.log("\(label): grew after \(String(format: "%.2f", took)) s (wait \(wait) s)")
        ctx.expect(took >= wait - 0.05, "\(label): grows after the wait", "\(took) s")
        try await self.taggedAtRest(ctx, "topbar.incognitoTag", "\(label): grown tag settled", in: w)
      }

      try await rest("leave")
      ctx.capture(w, "incognito-rested")
      await E2EInput.hover(to: away, in: w)
      try await ctx.waitUntil("leaving: back to its hat", timeout: 2) { !grown() }

      try await rest("click")
      let grownFrame = try ctx.unwrap(E2EViewFrames.frame("topbar.incognitoTag", in: w), "the grown tag")
      // On the word, over the address: the click is the address's.
      await E2EInput.click(at: NSPoint(x: grownFrame.maxX - 8, y: grownFrame.midY), in: w)
      try await ctx.waitUntil("a click: back to its hat", timeout: 2) { !grown() }
      try await ctx.waitUntil("the click reached the address: editing it", timeout: 3) { barOpen() }
      E2EInput.pressNow(.escape, in: w)
      try await ctx.waitUntil("the address bar closed", timeout: 3) { !barOpen() }

      try await rest("key")
      E2EInput.pressNow(.escape, in: w)
      try await ctx.waitUntil("a key: back to its hat", timeout: 2) { !grown() }

      try await rest("scroll")
      E2EInput.scroll(dy: -40, at: onHat, in: w)
      try await ctx.waitUntil("a scroll: back to its hat", timeout: 2) { !grown() }
      await E2EInput.hover(to: away, in: w)
      try await self.taggedAtRest(ctx, "topbar.incognitoTag", "Incognito tag settled at end", in: w)
      if film != nil { await ctx.sleep(0.4) }   // film pacing tail hold
      if let film { ctx.log("FILM incognito-rest: \(try await film.finish()) frames") }
    }
  }
}

extension E2ERegion {
  /// The region's average color (exact, unlike `dominant`'s 8-level bins: a gradient's color can sit on a bin edge).
  var mean: E2ECapture.Pixel {
    var sum = (r: 0, g: 0, b: 0)
    for i in 0..<count { sum.r += Int(pixels[i * 4]); sum.g += Int(pixels[i * 4 + 1]); sum.b += Int(pixels[i * 4 + 2]) }
    let n = max(count, 1)
    return E2ECapture.Pixel(r: (sum.r + n / 2) / n, g: (sum.g + n / 2) / n, b: (sum.b + n / 2) / n)
  }
}

extension UISuites {
  /// A `/theme/scroll.html` page (black header) shown in a workspace of its own, its top sampled and idle.
  @MainActor
  static func timingPage(_ ctx: E2EContext, _ query: [String: String]) async throws -> (any BrowserHandle, BrowserTab, NSWindow) {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let ids = try await ctx.workspace(d, "Timing", tree: [("t", [])], urls: [try ctx.fixture("/theme/scroll.html", query)])
    let tabID = try ctx.unwrap(ids["t"], "tab")
    try await ctx.clickRow(d, w, tabID)
    let browser = try await ctx.readyBrowser(d, w, tabID)
    let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
    if query["hover"] != nil {
      // The header turns blue under the pointer: the real pointer, where an earlier test left it, can be over it.
      let page = browser.view.convert(browser.view.bounds, to: nil)
      await E2EInput.hover(to: NSPoint(x: page.midX, y: page.midY), in: w)
    }
    let black = await ctx.poll(timeout: 8) { isBlack(band(tab)) && topSampleIdle(browser) }
    if !black {
      let hovered = try? await browser.evaluateJavaScript("document.getElementById('header').matches(':hover')")
      try ctx.require(false, "the header's black", "\(look(tab)), header hovered \(hovered ?? "?")")
    }
    return (browser, tab, w)
  }

  /// Whether the browser has an accepted top-edge sample with no capture pending and its scroll state settled.
  @MainActor static func topSampleIdle(_ browser: any BrowserHandle) -> Bool {
    guard browser.state.topEdgeSampled else { return false }
    let diag = DewEngineBootstrap.diagnostics(browser)
    let wanted = (diag["topSampleWanted"] as? NSNumber)?.boolValue ?? true
    let settled = (diag["pageScrollSettled"] as? NSNumber)?.boolValue ?? false
    let accepted = (diag["acceptedTopKey"] as? String) ?? ""
    return !wanted && settled && !accepted.isEmpty
  }

  @MainActor static func scrollSettled(_ browser: any BrowserHandle) -> Bool {
    (DewEngineBootstrap.diagnostics(browser)["pageScrollSettled"] as? NSNumber)?.boolValue ?? false
  }

  @MainActor static func band(_ tab: BrowserTab) -> RGBA? {
    if case .solid(let c)? = tab.liveState.toolbarAppearance { return c } else { return nil }
  }
  @MainActor static func look(_ tab: BrowserTab) -> String { band(tab)?.hex ?? String(describing: tab.liveState.toolbarAppearance) }
  static func isBlack(_ c: RGBA?) -> Bool { c.map { $0.r < 0.15 && $0.g < 0.15 && $0.b < 0.15 } ?? false }
  static func isBlue(_ c: RGBA?) -> Bool { c.map { $0.r < 0.12 && $0.b > 0.3 } ?? false }
  /// `/theme/scroll.html`'s feed (#f5f5f5) or a white header.
  static func isFeed(_ c: RGBA?) -> Bool { c.map { $0.r > 0.9 && $0.g > 0.9 && $0.b > 0.9 } ?? false }
  /// Its sticky header once scrolled (#ffcc00).
  static func isYellow(_ c: RGBA?) -> Bool { c.map { $0.r > 0.9 && $0.g > 0.7 && $0.g < 0.9 && $0.b < 0.2 } ?? false }
  /// Its dark section (#2a0b3d).
  static func isPurple(_ c: RGBA?) -> Bool { c.map { $0.r > 0.1 && $0.r < 0.25 && $0.g < 0.1 && $0.b > 0.17 && $0.b < 0.33 } ?? false }
}
