#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A page popped out into a mini-window keeps its rounded corners, all four, with the top bar shown or hidden, after the
/// top bar is switched while the mini-window is open, and after the page goes back to the main window and out again;
/// the main window's page keeps its own, and while the page is out, so does its placeholder there, in the page's place.
/// Read from the window server's picture of each window (the page's pixels are Chromium's, composited there), on a page
/// of one flat colour: just inside each corner of the page's rect, a rounded page leaves the frame showing; along each
/// edge the page shows.
extension UISuites {
  func addMiniWindowCornerTests(_ s: E2ESuite) {
    s.test("mini-window: the page keeps its rounded corners, with the top bar shown or hidden, switched while open and after popping out again",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let autoHide = app.preferences.enableAutoHideTopBar
      ctx.onCleanup { app.setBoolPreference(.enableAutoHideTopbar, autoHide) }
      let t = try await ctx.workspace(d, "Corners", tree: [("page", [])])
      let page = t["page"]
      let pageID = try ctx.unwrap(UUID(uuidString: page), "page id")
      try await ctx.clickRow(d, w, page)
      let b = try await ctx.readyBrowser(d, w, page, fixtureReady: false)
      try await ctx.loadFixture(b, "/glass/solid.html")
      ctx.onCleanup { if d.e2eMiniWindow(tabID: page) != nil { app.effects.miniWindows.close(tabID: pageID) } }

      let probe = MiniWindowCornerProbe(ctx: ctx, page: b)
      @MainActor func expectCorners(_ window: NSWindow, rounded: [String], _ name: String) async throws {
        try await probe.expect(window, rounded: rounded, name)
      }

      @MainActor func popOut() async throws -> NSWindow {
        await d.e2eOpenMiniWindow(tabID: page)
        try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: page) != nil }
        let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: page), "mini-window")
        ctx.env.registerOwnWindow(mini)
        try await ctx.waitUntil("page shown in the mini-window", timeout: 3) { b.view.window === mini }
        await ctx.sleep(0.5)   // the window's own fade in
        return mini
      }

      let all = ["top left", "top right", "bottom left", "bottom right"]
      // With the top bar shown its band rounds the card's top: the page's place under it is square there.
      let bottom = ["bottom left", "bottom right"]
      let scheme = app.colorScheme
      ctx.onCleanup { app.colorScheme = scheme }
      // In Light and Dark (the frame's glass differs). A 2x run (DEW_E2E_PIXEL_2X=1) moves each mini-window to a 2x screen.
      for (look, setting) in [("light", ColorSchemeSetting.light), ("dark", .dark)] {
        if d.e2eMiniWindow(tabID: page) != nil {
          app.effects.miniWindows.close(tabID: pageID)
          try await ctx.waitUntil("the mini-window has gone (\(look))", timeout: 4) { d.e2eMiniWindow(tabID: page) == nil }
          try await ctx.waitUntil("the page is back in the main window (\(look))", timeout: 4) { b.view.window === w }
        }
        app.colorScheme = setting
        // The main window, top bar hidden: its page rounded at all four corners. Shown, the band rounds the card's top
        // and the page under it is square there: its bottom corners only.
        app.setBoolPreference(.enableAutoHideTopbar, true)
        await ctx.sleep(0.5)
        try await expectCorners(w, rounded: all, "\(look)-main-top-bar-off")
        let pageOff = probe.pageFrame(w)
        app.setBoolPreference(.enableAutoHideTopbar, false)
        await ctx.sleep(0.5)
        try await expectCorners(w, rounded: ["bottom left", "bottom right"], "\(look)-main-top-bar-on")
        let pageOn = probe.pageFrame(w)

        // Popped out with the top bar shown, then hidden while open.
        var mini = try await popOut()
        try await PixelScreen.moveToTwoX(mini, ctx)
        try await expectCorners(mini, rounded: all, "\(look)-mini-top-bar-on")
        try await probe.expectPlaceholder(w, tab: pageID, at: pageOn, rounded: bottom, "\(look)-placeholder-top-bar-on")
        app.setBoolPreference(.enableAutoHideTopbar, true)
        await ctx.sleep(0.5)
        try await expectCorners(mini, rounded: all, "\(look)-mini-top-bar-switched-off")
        try await probe.expectPlaceholder(w, tab: pageID, at: pageOff, rounded: all, "\(look)-placeholder-top-bar-switched-off")

        // Back in the main window and out again, the top bar hidden, then shown while open.
        app.effects.miniWindows.close(tabID: pageID)
        try await ctx.waitUntil("the page is back in the main window", timeout: 4) { b.view.window === w }
        try await ctx.waitUntil("the mini-window has gone", timeout: 4) { d.e2eMiniWindow(tabID: page) == nil }
        await ctx.sleep(0.5)
        try await expectCorners(w, rounded: all, "\(look)-main-after-return")
        mini = try await popOut()
        try await PixelScreen.moveToTwoX(mini, ctx)
        try await expectCorners(mini, rounded: all, "\(look)-mini-top-bar-off")
        try await probe.expectPlaceholder(w, tab: pageID, at: pageOff, rounded: all, "\(look)-placeholder-top-bar-off")
        app.setBoolPreference(.enableAutoHideTopbar, false)
        await ctx.sleep(0.5)
        try await expectCorners(mini, rounded: all, "\(look)-mini-top-bar-switched-on")
        try await probe.expectPlaceholder(w, tab: pageID, at: pageOn, rounded: bottom, "\(look)-placeholder-top-bar-switched-on")
      }
    }

    // Dark, the sidebar docked, the window almost its screen's size: ⌥O pressed in the main window pops the page out
    // and pressed in the mini-window brings it back, with the top bar hidden, then again once "Always show top bar" is
    // switched on from the Commands bar. In a 2x run (DEW_E2E_PIXEL_2X=1) the windows are on a 2x screen.
    s.test("mini-window: ⌥O pops a dark, docked-sidebar window's page out rounded, before and after \"Always show top bar\" from the Commands bar",
           requires: [.shellDriver, .fixtures, .realEngine, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let saved = (autoHide: app.preferences.enableAutoHideTopBar, scheme: app.colorScheme, sidebar: app.layout.showLeftPanel,
                   frame: w.frame)
      ctx.onCleanup {
        system.env.modals.dismiss()
        app.setBoolPreference(.enableAutoHideTopbar, saved.autoHide)
        app.colorScheme = saved.scheme
        app.layout.showLeftPanel = saved.sidebar
        w.setFrame(saved.frame, display: true)
      }
      app.colorScheme = .dark
      app.layout.showLeftPanel = true
      app.setBoolPreference(.enableAutoHideTopbar, true)
      // A large window: up to 1440 x 900 pt, under the menu bar.
      let screen = await PixelScreen.twoX(ctx) ?? w.screen
      if let screen {
        let v = screen.visibleFrame
        w.setFrame(NSRect(x: v.minX, y: v.maxY - min(900, v.height), width: min(1440, v.width), height: min(900, v.height)), display: true)
        try await ctx.waitUntil("the main window on its screen", timeout: 5) { w.screen == screen }
      }
      ctx.log("main window \(NSStringFromRect(w.frame)) at \(w.backingScaleFactor)x on \(w.screen?.localizedName ?? "no screen")")
      let t = try await ctx.workspace(d, "Corners", tree: [("page", [])])
      let page = t["page"]
      let pageID = try ctx.unwrap(UUID(uuidString: page), "page id")
      ctx.onCleanup { if d.e2eMiniWindow(tabID: page) != nil { app.effects.miniWindows.close(tabID: pageID) } }
      try await ctx.clickRow(d, w, page)
      let b = try await ctx.readyBrowser(d, w, page, fixtureReady: false)
      try await ctx.loadFixture(b, "/glass/solid.html")
      let probe = MiniWindowCornerProbe(ctx: ctx, page: b)
      let all = ["top left", "top right", "bottom left", "bottom right"]

      /// ⌥O in the main window: the page in a mini-window, checked, then ⌥O in it: the page back.
      @MainActor func popOutAndBack(_ name: String, placeholder: [String]) async throws {
        let place = probe.pageFrame(w)
        w.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("main window key (\(name))", timeout: 3) { w.isKeyWindow }
        await E2EInput.press("o", modifiers: .option, in: w)
        try await ctx.waitUntil("⌥O opens the mini-window (\(name))", timeout: 4) {
          d.e2eMiniWindow(tabID: page).map { b.view.window === $0 } == true
        }
        let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: page), "mini-window")
        ctx.env.registerOwnWindow(mini)
        await ctx.sleep(0.6)   // its fade in
        ctx.log("\(name): mini-window \(NSStringFromRect(mini.frame)) at \(mini.backingScaleFactor)x on \(mini.screen?.localizedName ?? "no screen")")
        try await probe.expect(mini, rounded: all, "\(name)-mini")
        try await probe.expectPlaceholder(w, tab: pageID, at: place, rounded: placeholder, "\(name)-placeholder")
        try await ctx.waitUntil("mini-window key (\(name))", timeout: 3) { mini.isKeyWindow }
        await E2EInput.press("o", modifiers: .option, in: mini)
        try await ctx.waitUntil("⌥O brings the page back (\(name))", timeout: 4) { b.view.window === w && d.e2eMiniWindow(tabID: page) == nil }
        await ctx.sleep(0.5)
      }

      // The top bar hidden: the main window's page rounded at all four corners, popped out and back.
      try await probe.expect(w, rounded: all, "docked-top-bar-off-main")
      try await popOutAndBack("docked-top-bar-off", placeholder: all)

      // "Always show top bar" from the Commands bar.
      if system.currentLazySearchModel == nil { system.env.presentLazySearch() }
      try await ctx.waitUntil("Commands bar open", timeout: 3) { system.currentLazySearchModel != nil }
      let model = try ctx.unwrap(system.currentLazySearchModel, "Commands bar")
      try await ctx.waitUntil("the bar's field focused", timeout: 3) {
        w.firstResponder.map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
      }
      let editor = try ctx.unwrap(w.firstResponder as? NSTextView, "the field editor")
      editor.insertText("Always show top bar", replacementRange: editor.selectedRange())
      // The command's own row (a web search and the Settings row of the same title are listed too).
      @MainActor func isCommand(_ option: LazySearchOption) -> Bool { "\(option.action)" == "command(autoHideTopbar)" }
      try await ctx.waitUntil("the row is listed", timeout: 3) { model.flatOptions.contains(where: isCommand) }
      let row = try ctx.unwrap(model.flatOptions.firstIndex(where: isCommand), "the row")
      ctx.log("the bar lists \(model.flatOptions.prefix(4).map { "\($0.title) (\($0.action))" }), the row at \(row)")
      model.highlightedIndex = row
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("the top bar always shows", timeout: 5) { !app.preferences.enableAutoHideTopBar }
      system.env.modals.dismiss()
      await ctx.sleep(0.5)
      try await probe.expect(w, rounded: ["bottom left", "bottom right"], "docked-top-bar-on-main")
      try await popOutAndBack("docked-top-bar-on", placeholder: ["bottom left", "bottom right"])
    }
  }
}

/// Reads a popped-out or main-window page's corners and edges on screen (`UIMiniWindowCornerTests`), on a page whose
/// corners are one flat colour (`glass/solid.html`).
@MainActor
struct MiniWindowCornerProbe {
  let ctx: E2EContext
  let page: any BrowserHandle
  /// The fixture's colour at the page's corners and edges.
  let solid = E2ECapture.Pixel(hex: "#ff00ff")

  /// The page's corners and edges in `window`: (corner, edge) pixels, top left, top right, bottom left, bottom right
  /// (`samples(_:rect:_:)`), or nil while the page isn't in `window`.
  func samples(_ window: NSWindow, _ name: String) -> [(label: String, corner: E2ECapture.Pixel, edge: E2ECapture.Pixel)]? {
    guard let container = page.view.superview, container.window === window else { return nil }
    return samples(window, rect: container.convert(container.bounds, to: nil), name)
  }

  /// The corners and edges of `r` (window coordinates) in `window`: a corner 1 pt in from both edges; a bottom corner's
  /// edge 2 pt in from the bottom, a third of the way along from that corner, and a top corner's 2 pt in from its side,
  /// two thirds of the way down (off the top's right end, where a mini-window's first tip from another app sits over
  /// the page). Read from the screen where the run takes screen captures (what a person sees: the window server may
  /// show a page there otherwise than in its picture of the window alone), else from the window's picture.
  func samples(_ window: NSWindow, rect r: CGRect, _ name: String) -> [(label: String, corner: E2ECapture.Pixel, edge: E2ECapture.Pixel)]? {
    guard let image = E2ECapture.windowImage(window) else { return nil }
    let screen = E2ECapture.screenImage(in: window.frame)
    let read = screen ?? image
    // Top-left image coordinates (the window's frame, without its shadow).
    let rect = CGRect(x: r.minX, y: window.frame.height - r.maxY, width: r.width, height: r.height)
    let scale = CGFloat(read.width) / window.frame.width
    let points: [(String, CGPoint, CGPoint)] = [
      ("top left", CGPoint(x: rect.minX + 1, y: rect.minY + 1), CGPoint(x: rect.minX + 2, y: rect.minY + rect.height * 2 / 3)),
      ("top right", CGPoint(x: rect.maxX - 1, y: rect.minY + 1), CGPoint(x: rect.maxX - 2, y: rect.minY + rect.height * 2 / 3)),
      ("bottom left", CGPoint(x: rect.minX + 1, y: rect.maxY - 1), CGPoint(x: rect.minX + rect.width / 3, y: rect.maxY - 2)),
      ("bottom right", CGPoint(x: rect.maxX - 1, y: rect.maxY - 1), CGPoint(x: rect.maxX - rect.width / 3, y: rect.maxY - 2)),
    ]
    var out: [(String, E2ECapture.Pixel, E2ECapture.Pixel)] = []
    for (label, corner, edge) in points {
      guard let c = E2ECapture.pixel(read, atTopLeftPoint: corner, scale: scale),
            let e = E2ECapture.pixel(read, atTopLeftPoint: edge, scale: scale) else { return nil }
      out.append((label, c, e))
    }
    // The window, and its corners up close (40 pt round each): the window server's picture of it, and the screen's
    // there when the run takes screen captures (the frame's glass as it shows, not as a window alone draws it).
    var pictures = [("window", image)]
    if let screen { pictures.append(("screen", screen)) }
    for (kind, picture) in pictures {
      let s = CGFloat(picture.width) / window.frame.width
      if let png = E2ECapture.pngData(picture) { ctx.attach(png, name: "\(name)-\(kind).png", allowedWhenPrivate: true) }
      for (label, corner, _) in points {
        let crop = CGRect(x: (corner.x - 20) * s, y: (corner.y - 20) * s, width: 40 * s, height: 40 * s)
        if let piece = picture.cropping(to: crop), let png = E2ECapture.pngData(piece) {
          ctx.attach(png, name: "\(name)-\(kind)-\(label.replacingOccurrences(of: " ", with: "-")).png", allowedWhenPrivate: true)
        }
      }
    }
    return out.map { (label: $0.0, corner: $0.1, edge: $0.2) }
  }

  /// The page in `window` shows along every edge and is rounded at the corners in `rounded`.
  func expect(_ window: NSWindow, rounded: [String], _ name: String) async throws {
    // Painted: every edge shows the page (a page just moved draws a frame or two later).
    var got = samples(window, name)
    if got?.allSatisfy({ $0.edge.close(to: solid, tolerance: 40) }) != true {
      _ = await ctx.poll(timeout: 3) { samples(window, name)?.allSatisfy { $0.edge.close(to: solid, tolerance: 40) } == true }
      got = samples(window, name)
    }
    let sampled = try ctx.unwrap(got, "\(name): a picture of the window with the page in it")
    for s in sampled {
      ctx.expect(s.edge.close(to: solid, tolerance: 40), "\(name): the page shows along its \(s.label) edge", "\(s.edge)")
      if rounded.contains(s.label) {
        ctx.expect(!s.corner.close(to: solid, tolerance: 40), "\(name): the page's \(s.label) corner is rounded", "\(s.corner)")
      }
    }
  }

  /// The page's own view in `window` (window coordinates), or nil while it isn't there.
  func pageFrame(_ window: NSWindow) -> CGRect? {
    page.view.window === window ? page.view.convert(page.view.bounds, to: nil) : nil
  }

  /// While the page is in a mini-window, the main window `window` shows its placeholder in the page's place ("Page open
  /// in mini-window", `content.poppedOutPlaceholder.<id>`): at `place` (the page's frame there, `pageFrame`, before it
  /// went out), rounded at the corners in `rounded` as the page is: there the frame around it shows, not its own colour
  /// (read along its edges).
  func expectPlaceholder(_ window: NSWindow, tab: UUID, at place: CGRect?, rounded: [String], _ name: String) async throws {
    let id = "content.poppedOutPlaceholder.\(tab.uuidString)"
    try await ctx.waitUntil("\(name): the main window shows the page's placeholder", timeout: 3) { E2EViewFrames.frame(id, in: window) != nil }
    await ctx.sleep(0.3)   // drawn
    let frame = try ctx.unwrap(E2EViewFrames.frame(id, in: window), "\(name): the placeholder")
    let page = try ctx.unwrap(place, "\(name): the page's frame in the main window")
    let off = max(abs(frame.minX - page.minX), abs(frame.minY - page.minY), abs(frame.maxX - page.maxX), abs(frame.maxY - page.maxY))
    ctx.expect(off <= 1, "\(name): the placeholder is in the page's place", "\(NSStringFromRect(frame)), the page at \(NSStringFromRect(page))")
    let sampled = try ctx.unwrap(samples(window, rect: frame, name), "\(name): a picture of the main window")
    let colour = sampled[0].edge
    for s in sampled {
      ctx.expect(s.edge.close(to: colour), "\(name): the placeholder shows along its \(s.label) edge", "\(s.edge) (\(colour) at its top left)")
      if rounded.contains(s.label) {
        ctx.expect(!s.corner.close(to: s.edge), "\(name): the placeholder's \(s.label) corner is rounded", "\(s.corner) (its own \(s.edge))")
      }
    }
  }
}
