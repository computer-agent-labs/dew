import AppKit
import DewCore
import DewEngine

/// The find bar sits right under the page's toolbar band and reads as part of it. A page's top is sampled a few seconds
/// after it shows, while the band already has its `theme-color`; the palette has no title-bar colour from that, so a
/// bar on the palette's colours came out in the frame's look (or the previous page's) until the sample (found
/// 2026-11-01). The palette's state before a sample is set directly, so the test doesn't race the sample. Read from a
/// window capture: the bar's fill, its field and its Done button.
extension UISuites {
  func addFindBarTests(_ s: E2ESuite) {
    s.test("find bar: before the page's top is sampled it has the band's look", requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let palette = app.palette
      let previousScheme = app.preferences.colorScheme, previousSystem = palette.systemIsDark
      defer {
        palette.systemIsDark = previousSystem
        app.preferences.colorScheme = previousScheme
        app.updatePalette()
      }
      app.preferences.colorScheme = .magic
      app.updatePalette()

      @MainActor func open(_ path: String) async throws -> (tab: BrowserTab, browser: any BrowserHandle) {
        let ids = try await ctx.workspace(d, "Find \(path)", tree: [("t", [])], urls: [try ctx.fixture(path)])
        let tabID = try ctx.unwrap(ids["t"], "tab")
        try await ctx.clickRow(d, w, tabID)
        let browser = try await ctx.readyBrowser(d, w, tabID)
        let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
        try await ctx.waitUntil("the band has the page's colour", timeout: 8) { tab.liveState.toolbarAppearance != nil }
        return (tab, browser)
      }

      /// Window coordinates (bottom-left origin); the bar is about 50 pt tall from the page's top, its Done button 60 pt
      /// wide and 10 pt in from the right, the field left of it (and of the arrows, once there's a result). Strips clear
      /// of the labels.
      @MainActor func check(_ name: String, browser: any BrowserHandle, light: Bool) throws {
        let image = try ctx.unwrap(ctx.capture(w, name), "window capture")
        let scale = CGFloat(image.width) / w.frame.width, height = w.frame.height
        let page = browser.view.convert(browser.view.bounds, to: nil)
        let y = page.maxY - 28
        func region(_ x: CGFloat, _ width: CGFloat) -> E2ECapture.Pixel? {
          E2ERegion(image, NSRect(x: x, y: y, width: width, height: 8), windowHeight: height, scale: scale)?.dominant
        }
        let parts = [("bar", region(page.minX + 24, 200)), ("field", region(page.maxX - 190, 20)), ("Done", region(page.maxX - 67, 5))]
        for (part, pixel) in parts {
          let pixel = try ctx.unwrap(pixel, "\(name): \(part) region")
          let lightness = (pixel.r + pixel.g + pixel.b) / 3
          ctx.log("\(name): \(part) \(pixel)")
          ctx.expect(light ? lightness > 190 : lightness < 110, "\(name): the \(part) is \(light ? "light" : "dark"), like the band", pixel.description)
        }
      }

      @MainActor func withBar(_ tab: BrowserTab, _ body: () async throws -> Void) async rethrows {
        tab.liveState.isFinding = true
        defer { tab.liveState.isFinding = false }
        await ctx.sleep(0.6)
        try await body()
      }

      // A dark Mac, a light page.
      palette.systemIsDark = true
      let cream = try await open("/theme/cream.html")
      let creamTheme = PageColors(themeColor: RGBA(r: 1, g: 253 / 255, b: 246 / 255))
      try await withBar(cream.tab) {
        // Fresh from a New Page: no colours held, the title bar follows the Mac.
        palette.apply(page: nil)
        palette.apply(page: creamTheme)
        ctx.expect(palette.titleBarColorScheme == nil, "the palette has no title-bar colour before the sample")
        await ctx.sleep(0.3)
        try check("light page on a dark Mac before the sample", browser: cream.browser, light: true)
        // From a dark page: its colours are held until this page's arrive.
        palette.apply(page: PageColors(sampledTop: RGBA(r: 0.08, g: 0.09, b: 0.11)))
        palette.apply(page: creamTheme)
        ctx.expect(palette.titleBarColorScheme == .dark, "the palette holds the dark page's title bar before the sample")
        await ctx.sleep(0.3)
        try check("light page after a dark one before the sample", browser: cream.browser, light: true)
        app.updatePalette()
        await ctx.sleep(0.3)
        try check("light page on a dark Mac", browser: cream.browser, light: true)
      }

      // A light Mac, a dark page.
      palette.systemIsDark = false
      let night = try await open("/theme/night.html")
      try await withBar(night.tab) {
        palette.apply(page: nil)
        palette.apply(page: PageColors(themeColor: RGBA(r: 20 / 255, g: 22 / 255, b: 28 / 255)))
        await ctx.sleep(0.3)
        try check("dark page on a light Mac before the sample", browser: night.browser, light: false)
        app.updatePalette()
        await ctx.sleep(0.3)
        try check("dark page on a light Mac", browser: night.browser, light: false)
      }
    }
  }
}
