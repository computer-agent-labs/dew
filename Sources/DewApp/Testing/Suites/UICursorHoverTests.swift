#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// What covers a page keeps its own pointer (with Settings open the pointer was gone except over its buttons).
/// Chromium's page view keeps a cursor rect with the page's last cursor over the whole page, and a covered page gets no
/// moves (`updateMouseShield`): under Settings or any other command modal, a page that had hidden its pointer
/// (`cursor: none`) hid it there too. The floating sidebar's panel didn't leak (a guard here), but a sidebar hidden by a path
/// that didn't lift the shield left the page frozen.
extension UISuites {
  func addCursorHoverTests(_ s: E2ESuite) {
    s.test("cursor hover: Settings, Lazy Search and the floating sidebar over a page that hides the pointer show the arrow; the page has it back after",
           timeout: 90, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let floating = app.layout.leftPanelFloatingEnabled, showing = app.layout.showLeftPanel
      ctx.onCleanup { app.setLeftPanel(showing: showing, floating: floating) }
      app.setLeftPanel(showing: true, floating: false)
      let ids = try await ctx.workspace(d, "Cursor", tree: [("c", [])], urls: [try ctx.fixture("/cursor/hover.html")])
      let tabID = try ctx.unwrap(ids["c"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let browser = try await ctx.readyBrowser(d, w, tabID)
      try await ctx.env.ensureForeground(w)
      await ctx.sleep(0.6)

      @MainActor func page() -> NSRect { browser.view.convert(browser.view.bounds, to: nil) }
      @MainActor func moves() async -> Int {
        (try? await browser.evaluateJavaScript("window.__moves")).flatMap { Int("\($0)") } ?? -1
      }
      /// The real pointer to `p` in small steps, as a person's; the pointer's look once it rests.
      @MainActor func pointer(at p: NSPoint, _ label: String) async -> String {
        for dx in [8.0, 4.0, 0.0] {
          await E2EInput.hover(to: NSPoint(x: p.x + dx, y: p.y), in: w)
          await ctx.sleep(0.03)
        }
        await ctx.sleep(0.3)
        let name = Self.cursorName(NSCursor.currentSystem)
        ctx.log("\(label): pointer \(name); sidebar shown \(app.layout.showLeftPanel); modal \(app.isAnyModalShowing)")
        return name
      }
      @MainActor func expectPointer(at p: NSPoint, _ label: String, _ wanted: String, _ what: String) async {
        let seen = await pointer(at: p, label)
        ctx.expectEqual(seen, wanted, what)
      }
      let center = NSPoint(x: page().midX, y: page().midY)
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      ctx.onCleanup { env.modals.dismiss() }

      /// A part of Settings with nothing to click, over the page: its tab list's empty end, below the last tab, on the list's
      /// card (in a short window it can end there, and below it is the panel's edge or the backdrop, not Settings' empty
      /// part). The page's middle can fall on one of its rows, which show the hand, depending on the screen's size.
      @MainActor func settingsEmpty() async throws -> NSPoint {
        let last = try await ctx.visibleControl("preferences.category.Advanced", in: w, "Settings' last tab")
        let p = NSPoint(x: last.midX, y: last.minY - last.height)
        var card: NSRect?
        func walk(_ v: NSView) {
          if card == nil, v is EmbossedCard, v.superview is PreferencesView { card = v.convert(v.bounds, to: nil) }
          v.subviews.forEach(walk)
        }
        (w.contentView?.superview ?? w.contentView).map(walk)
        let list = try ctx.unwrap(card, "Settings' list card")
        try ctx.require(list.insetBy(dx: 2, dy: 2).contains(p), "Settings' empty end is on its list's card", "\(p) on \(list)")
        try ctx.require(page().contains(p), "Settings' empty end is over the page")
        return p
      }

      // Settings over the page, opened with the page's hidden pointer showing: the arrow where it has nothing to click,
      // the hand on its tabs, the page's own pointer once it's gone.
      await expectPointer(at: center, "the page", "invisible", "the page hides its pointer")
      env.modals.present(.accountPreferences(.general))
      try await ctx.waitUntil("Settings shows", timeout: 5) { app.isAnyModalShowing }
      await ctx.sleep(0.8)
      let empty = try await settingsEmpty()
      await expectPointer(at: empty, "Settings' empty part", "arrow", "Settings' empty part shows the arrow")
      await expectPointer(at: NSPoint(x: center.x, y: page().minY + page().height * 0.3), "Settings, lower", "arrow", "and lower down")
      let tab = try await ctx.visibleControl("preferences.category.Advanced", in: w, "Settings' Advanced tab")
      await expectPointer(at: NSPoint(x: tab.midX, y: tab.midY), "a Settings tab", "hand", "its tabs show the hand")
      _ = ctx.capture(w, "cursor-hover-settings")
      env.modals.dismiss()
      try await ctx.waitUntil("Settings goes", timeout: 5) { !app.isAnyModalShowing }
      await ctx.sleep(0.5)
      await expectPointer(at: center, "the page after Settings", "invisible", "the page's own (hidden) pointer is back")

      // Any modal over the page, not only Settings: Lazy Search.
      env.modals.present(.lazySearch(LazySearchRequest(filter: .command)))
      try await ctx.waitUntil("Lazy Search shows", timeout: 5) { app.isAnyModalShowing }
      await ctx.sleep(0.8)
      await expectPointer(at: center, "Lazy Search over the page", "arrow", "Lazy Search over the page shows the arrow")
      _ = ctx.capture(w, "cursor-hover-lazy-search")
      env.modals.dismiss()
      try await ctx.waitUntil("Lazy Search goes", timeout: 5) { !app.isAnyModalShowing }
      await ctx.sleep(0.5)
      await expectPointer(at: center, "the page after Lazy Search", "invisible", "and the page's own after it")

      // A cross-site navigation while Settings is up gives the page a new page view, which the shield doesn't know until it
      // next changes: Chromium's own check of what's under the pointer keeps it under Settings (a guard).
      env.modals.present(.accountPreferences(.general))
      try await ctx.waitUntil("Settings shows again", timeout: 5) { app.isAnyModalShowing }
      await ctx.sleep(0.8)
      let emptyAgain = try await settingsEmpty()
      await expectPointer(at: emptyAgain, "Settings, before the navigation", "arrow", "Settings shows the arrow before the navigation")
      let pageViewBefore = Self.renderWidgetView(in: browser.view)
      var other = try ctx.unwrap(URLComponents(url: try ctx.fixture("/cursor/hover.html", ["site": "2"]), resolvingAgainstBaseURL: false),
                                 "fixture address")
      other.host = other.host == "localhost" ? "127.0.0.1" : "localhost"
      let otherHost = other.host ?? ""
      browser.load(try ctx.unwrap(other.url, "the other site's address"))
      _ = try await ctx.waitForJS(browser, "location.hostname === '\(otherHost)' && window.__ready === true", timeout: 15)
      await ctx.sleep(0.5)
      ctx.log("the navigation gave the page a new page view: \(Self.renderWidgetView(in: browser.view) !== pageViewBefore)")
      let emptyNavigated = try await settingsEmpty()
      await expectPointer(at: emptyNavigated, "Settings over the navigated page", "arrow", "Settings over the navigated page shows the arrow")
      env.modals.dismiss()
      try await ctx.waitUntil("Settings goes after the navigation", timeout: 5) { !app.isAnyModalShowing }
      await ctx.sleep(0.5)
      await expectPointer(at: center, "the navigated page", "invisible", "the navigated page's own pointer after Settings")

      // The floating sidebar out from the edge: its panel's empty part over the page shows the arrow.
      app.setLeftPanel(showing: false, floating: true)
      await ctx.sleep(0.8)
      await expectPointer(at: center, "the page, floating sidebar", "invisible", "the page hides its pointer")
      _ = await pointer(at: NSPoint(x: 0.5, y: center.y), "the edge")
      try await ctx.waitUntil("the floating sidebar comes out", timeout: 3) { app.layout.showLeftPanel }
      await ctx.sleep(0.5)
      let panel = NSPoint(x: 120, y: page().minY + page().height * 0.3)
      await expectPointer(at: panel, "the panel's empty part", "arrow", "the panel over the page shows the arrow")
      // Hidden by a path that doesn't go through the edge (the resize handle's double-click): the page takes the pointer
      // again, its own included.
      withAppAnimation(.fastSnap) { app.layout.showLeftPanel = false }
      await ctx.sleep(0.6)
      let before = await moves()
      _ = await pointer(at: center, "the page, the sidebar away")
      await expectPointer(at: NSPoint(x: center.x + 30, y: center.y + 10), "the page, moved", "invisible",
                          "the page's own pointer once the sidebar is away")
      let after = await moves()
      ctx.expect(after > before, "the page gets the pointer's moves once the sidebar is away", "\(after) after \(before)")
    }
  }

  /// Chromium's page view under `view` (a navigation to another site can replace it).
  @MainActor static func renderWidgetView(in view: NSView) -> NSView? {
    if NSStringFromClass(type(of: view)) == "RenderWidgetHostViewCocoa" { return view }
    for sub in view.subviews { if let found = renderWidgetView(in: sub) { return found } }
    return nil
  }

  /// A cursor by name: AppKit's arrow, hand and I-beam, "invisible" for an image with no visible pixel, else its size.
  @MainActor static func cursorName(_ cursor: NSCursor?) -> String {
    guard let cursor else { return "nil" }
    let tiff = cursor.image.tiffRepresentation
    for (name, k) in [("arrow", NSCursor.arrow), ("hand", .pointingHand), ("iBeam", .iBeam)]
    where cursor === k || (tiff != nil && tiff == k.image.tiffRepresentation) {
      return name
    }
    guard let cg = cursor.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return "no image" }
    let width = cg.width, height = cg.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
      guard let c = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
      c.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawn else { return "undrawn" }
    return stride(from: 3, to: pixels.count, by: 4).contains { pixels[$0] > 8 } ? "other \(width)x\(height)" : "invisible"
  }
}
