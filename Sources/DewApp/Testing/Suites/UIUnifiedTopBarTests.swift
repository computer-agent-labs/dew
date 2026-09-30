import AppKit
import DewCore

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
        guard let c = tab.liveState.toolbarColor else { return false }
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
