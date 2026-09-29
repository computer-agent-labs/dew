import AppKit
import DewCore

/// Unified top bar (request, 2026-09-29): the URL row sits on the page's own card, on a band coloured like the
/// page's top, so the bar and the page read as one piece — in every theme, not only Magic. Read from a window capture:
/// the band above the title pill against the page's first rows and the frame beside the card.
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
      }
    }
  }
}
