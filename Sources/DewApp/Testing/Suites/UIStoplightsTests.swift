#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

extension E2EWindowHelpers {
  /// Every set of lights shown in `window` (the floating panel's and the band's under it both count; a copy kept laid
  /// out but faded out or hidden doesn't): close, minimize, full screen, in points from the window's top-left.
  static func visibleStoplights(in window: NSWindow) -> [[NSRect]] {
    let height = window.contentView?.bounds.height ?? window.frame.height
    var sets: [[NSRect]] = []
    func shown(_ view: NSView) -> Bool {
      !view.isHiddenOrHasHiddenAncestor
        && !sequence(first: view, next: \.superview).contains { $0.alphaValue < 0.5 || ($0.layer?.opacity ?? 1) < 0.5 }
    }
    func walk(_ view: NSView) {
      if let group = view as? TrafficLights {
        if shown(group), group.subviews.count == 3 {
          sets.append(group.subviews.map { light in
            let r = light.convert(light.bounds, to: nil)
            return NSRect(x: r.minX, y: height - r.maxY, width: r.width, height: r.height)
          })
        }
        return
      }
      view.subviews.forEach(walk)
    }
    window.contentView.map(walk)
    return sets
  }
}

/// The stoplights take macOS's own size, gap and place:
/// 14 pt lights 9 pt apart on macOS 26 and later (12 pt, 8 pt on 15), centered on the top bar's row with the sidebar
/// toggle, 26 pt down as in macOS's unified toolbar, the row 5 pt above the sidebar's column; over a docked sidebar the close light's
/// center is 26 pt from the window's left edge too; on the card's band (the sidebar hidden, its floating panel, the
/// sidebar on the right) 23 pt to its edge; in a mini-window as far in as it is down. Each place is captured
/// (`stoplights-<place>`).
extension UISuites {
  func addStoplightsTests(_ s: E2ESuite) {
    s.test("stoplights: macOS's size and gap, and their place over a docked sidebar, on the card, in the floating panel, with the sidebar on the right and in a mini-window",
           timeout: 90, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let layout = app.layout
      let (placement, floating, shown) = (app.sidebarPlacement, layout.leftPanelFloatingEnabled, layout.showLeftPanel)
      ctx.onCleanup {
        app.sidebarPlacement = placement
        layout.leftPanelFloatingEnabled = floating
        layout.showLeftPanel = shown
      }
      let size = Metrics.stoplightSize, pitch = Metrics.stoplightSize + Metrics.stoplightSpacing
      ctx.log("macOS \(ProcessInfo.processInfo.operatingSystemVersionString): lights \(size) pt, \(pitch) pt apart")

      @MainActor func check(_ place: String, _ prefix: String, in window: NSWindow, left: CGFloat?, rowMidY: CGFloat?) {
        let all = E2EWindowHelpers.visibleStoplights(in: window)
        // The ids say whose they are (the main window's or a mini-window's).
        ctx.expect(E2EViewFrames.taggedView("\(prefix).trafficLights.close", in: window) != nil, "\(prefix)'s lights are in the window")
        guard ctx.expect(!all.isEmpty, "\(place): the stoplights are laid out") else { return }
        for set in all {
          let (close, minimize, zoom) = (set[0], set[1], set[2])
          let line = String(format: "%@: close %.1f, %.1f, %.1f × %.1f; pitch %.1f, %.1f", place, close.minX, close.minY, close.width,
                            close.height, minimize.minX - close.minX, zoom.minX - minimize.minX)
          ctx.log(line)
          ctx.expect(abs(close.width - size) <= 0.5 && abs(close.height - size) <= 0.5 && abs(zoom.width - size) <= 0.5,
                     "\(place): each light is \(size) pt", line)
          ctx.expect(abs(minimize.minX - close.minX - pitch) <= 0.5 && abs(zoom.minX - minimize.minX - pitch) <= 0.5,
                     "\(place): the lights are \(Metrics.stoplightSpacing) pt apart", line)
          ctx.expect(abs(minimize.midY - close.midY) <= 0.5 && abs(zoom.midY - close.midY) <= 0.5, "\(place): on one line", line)
          if let left { ctx.expect(abs(close.minX - left) <= 0.5, "\(place): the close light is \(left) pt from the window's left edge", line) }
          // A mini-window's header: as far in as down (macOS's lights in every window style).
          else { ctx.expect(abs(close.midX - close.midY) <= 0.5, "\(place): the close light's center is as far in as it is down", line) }
      let expectedMidY = Metrics.appMargin + (Metrics.topBarHeight - Metrics.appMargin) / 2 - Metrics.topBarRowLift
      if let rowMidY {
        ctx.expect(abs(close.midY - rowMidY) <= 0.5, "\(place): centered on the row with the sidebar toggle", "\(line); row \(rowMidY)")
        ctx.expect(abs(close.midY - expectedMidY) <= 0.5, "\(place): the close light's center is \(expectedMidY) pt down on the row", line)
      }
        }
      }
      /// The sidebar toggle's middle, from the window's top (the row's), and that it starts past the lights.
      @MainActor func toggle(_ place: String, after lightsEnd: CGFloat?) -> CGFloat? {
        guard let f = E2EViewFrames.frame("topbar.sidebarToggle", in: w) else { return nil }
        let height = w.contentView?.bounds.height ?? w.frame.height
        if let lightsEnd { ctx.expect(f.minX >= lightsEnd + 10, "\(place): the sidebar toggle starts clear of the lights", NSStringFromRect(f)) }
        return height - f.midY
      }
      @MainActor func settle(_ place: String) async {
        app.updateMouseShield()
        await ctx.sleep(0.9)
        _ = ctx.capture(w, "stoplights-\(place)")
      }
      let lightsWidth = 3 * size + 2 * Metrics.stoplightSpacing

      // Over a docked sidebar on the left: on the frame.
      app.sidebarPlacement = .left
      layout.leftPanelFloatingEnabled = false
      layout.showLeftPanel = true
      await settle("docked")
      check("docked", "topbar", in: w, left: TopBar.stoplightsInset,
            rowMidY: toggle("docked", after: TopBar.stoplightsInset + lightsWidth))
      // Under the row, the sidebar's column starts where the strip ends, symmetric 8 pt under the row.
      if let column = E2EViewFrames.frame("sidebar", in: w) {
        let height = w.contentView?.bounds.height ?? w.frame.height
        let expectedMidY = Metrics.appMargin + (Metrics.topBarHeight - Metrics.appMargin) / 2 - Metrics.topBarRowLift
        let expectedGap = ShellGeometry.topBarHeight - (expectedMidY + Metrics.topBarRowHeight / 2)
        let gap = (height - column.maxY) - (expectedMidY + Metrics.topBarRowHeight / 2)
        ctx.log(String(format: "docked: the sidebar's column %.1f pt down, %.1f pt under the row", height - column.maxY, gap))
        ctx.expect(abs(height - column.maxY - ShellGeometry.topBarHeight) <= 0.5 && abs(gap - expectedGap) <= 0.5,
                   "docked: the sidebar's column starts \(ShellGeometry.topBarHeight) pt down, \(expectedGap) pt under the row", String(format: "%.1f", gap))
      } else {
        ctx.expect(false, "docked: the sidebar's column is laid out")
      }

      // The sidebar hidden: on the page's card band.
      layout.showLeftPanel = false
      await settle("hidden")
      check("hidden", "topbar", in: w, left: TopBar.cardStoplightsInset,
            rowMidY: toggle("hidden", after: TopBar.cardStoplightsInset + lightsWidth))

      // Its floating panel shown over the page: the panel's lights where the band's are.
      layout.showLeftPanel = true
      try await ctx.waitUntil("the floating panel shows", timeout: 3) { layout.showLeftPanel && layout.leftPanelFloatingEnabled }
      await settle("floating-panel")
      check("floating panel", "topbar", in: w, left: TopBar.cardStoplightsInset, rowMidY: nil)

      // The sidebar docked on the right: the lights alone on the card's band.
      layout.leftPanelFloatingEnabled = false
      layout.showLeftPanel = true
      app.sidebarPlacement = .right
      await settle("right")
      check("sidebar on the right", "topbar", in: w, left: TopBar.cardStoplightsInset, rowMidY: toggle("sidebar on the right", after: nil))
      app.sidebarPlacement = .left

      // A mini-window.
      let t = try await ctx.workspace(d, "Stoplights", tree: [("m", [])], urls: [try ctx.fixture("/tab", ["n": "41"])])
      let id = t["m"]
      let tabID = try ctx.unwrap(UUID(uuidString: id), "page id")
      try await ctx.clickRow(d, w, id)
      _ = try await ctx.readyBrowser(d, w, id)
      await d.e2eOpenMiniWindow(tabID: id)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: id) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: id), "mini-window")
      ctx.env.registerOwnWindow(mini)
      ctx.onCleanup { app.effects.miniWindows.close(tabID: tabID) }
      mini.makeKeyAndOrderFront(nil)
      await ctx.sleep(0.9)
      _ = ctx.capture(mini, "stoplights-mini-window")
      check("mini-window", "miniWindow", in: mini, left: nil, rowMidY: nil)
    }

    // The rim at a light's left edge against its middle, read from the drawn picture: macOS's own close button is 0.72 on a
    // 1x screen and 0.4 on a 2x one (macOS 27).
    s.test("stoplights glass: the rim is as soft as macOS's on a 1x screen and crisp at 2x",
           timeout: 30, requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let appearance = try ctx.unwrap(NSAppearance(named: .aqua), "light appearance")
      let colors: [(String, NSColor)] = [("close", .accentComplement), ("minimize", Swatch.mandarin), ("full screen", .accentSide)]
      for (name, color) in colors {
        for scale in [1, 2] as [CGFloat] {
          let image = try ctx.unwrap(StoplightGlass.image(color: color.cgColor(in: appearance), diameter: 14, dark: false, scale: scale), "picture")
          ctx.expect(image.width == Int((14 + 2 * StoplightGlass.margin) * scale), "\(name) at \(Int(scale))x: at the screen's own pixels")
          let bitmap = NSBitmapImageRep(cgImage: image)
          @MainActor func brightness(_ x: Int) throws -> CGFloat {
            let c = try ctx.unwrap(bitmap.colorAt(x: x, y: image.height / 2)?.usingColorSpace(.sRGB), "pixel")
            let level = 0.3 * c.redComponent + 0.59 * c.greenComponent + 0.11 * c.blueComponent
            return level * c.alphaComponent + 0.9 * (1 - c.alphaComponent)   // over a light window
          }
          let rim = try brightness(Int(StoplightGlass.margin * scale)) / brightness(image.width / 2)
          let line = String(format: "%.2f", rim)
          ctx.log("\(name) at \(Int(scale))x: rim \(line) of the face")
          if scale == 1 {
            ctx.expect(rim >= 0.62 && rim <= 0.85, "\(name): a soft rim on a 1x screen", line)
          } else {
            ctx.expect(rim <= 0.6, "\(name): a crisp rim on a 2x screen", line)
          }
        }
      }
      _ = ctx.capture(w, "stoplights-glass")
    }

    s.test("stoplight island: only the upper left corner reveals window controls over the page",
           timeout: 45, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (driver, window) = try await ctx.shell()
      try await ctx.env.ensureForeground(window)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let content = try ctx.unwrap(window.contentView, "window content")
      let layout = E2ESidebarLayout(app.layout)
      let (placement, address, island) = (app.sidebarPlacement, app.preferences.addressBarInSidebar, app.preferences.stoplightIsland)
      let frame = window.frame
      ctx.onCleanup {
        app.setBoolPreference(.stoplightIsland, island)
        app.setBoolPreference(.addressBarInSidebar, address)
        app.sidebarPlacement = placement
        layout.restore(app.layout)
        window.setFrame(frame, display: true)
      }
      try await PixelScreen.moveToTwoX(window, ctx)
      app.sidebarPlacement = .right
      app.setLeftPanel(showing: true, floating: false)
      app.setBoolPreference(.addressBarInSidebar, true)
      app.setBoolPreference(.stoplightIsland, false)
      let ids = try await ctx.workspace(driver, "Window controls", tree: [("page", [])], urls: [try ctx.fixture("/nav/a.html")])
      await driver.e2eSelectWorkspace(id: ids.ws)
      let browser = try await ctx.readyBrowser(driver, window, try ctx.unwrap(ids["page"], "page"))
      let height = content.bounds.height
      @MainActor func hover(_ x: CGFloat, _ y: CGFloat) async {
        await E2EInput.hover(to: CGPoint(x: x, y: height - y), in: window)
      }
      @MainActor func groups() -> [[CGRect]] { E2EWindowHelpers.visibleStoplights(in: window) }
      @MainActor func onRight() -> Bool {
        let sets = groups()
        return sets.count == 1 && sets[0][0].midX > content.bounds.midX
      }
      await hover(content.bounds.midX, 120)
      try await ctx.waitUntil("the right sidebar owns the buttons", timeout: 3) { onRight() }
      try await E2EWindowHelpers.captureBothAppearances(ctx, window, "island-off")
      app.setBoolPreference(.stoplightIsland, true)
      try await ctx.waitUntil("no second set in the sidebar", timeout: 3) { groups().isEmpty }
      let page = browser.view.convert(browser.view.bounds, to: nil)
      for (x, y) in [(content.bounds.midX, 1.0), (1.0, height / 2)] {
        await hover(x, y)
        await ctx.sleep(0.15)
        ctx.expect(groups().isEmpty, "the middle of an edge leaves the page clear")
      }
      try await E2EWindowHelpers.captureBothAppearances(ctx, window, "island-hidden")
      await hover(20, 1)
      try await ctx.waitUntil("one group drops down from the top left", timeout: 3) { groups().count == 1 }
      let buttons = try ctx.unwrap(groups().first, "island controls")
      ctx.expect(buttons[0].midX == Metrics.stoplightCenterInset, "close has the usual left inset")
      try await E2EWindowHelpers.captureBothAppearances(ctx, window, "island-open")
      if E2EShots.enabled {
        // Also show the outline away from the page heading.
        _ = try await browser.evaluateJavaScript("scrollTo(0, 180); scrollY")
        try await E2EWindowHelpers.captureBothAppearances(ctx, window, "island-outline")
        _ = try await browser.evaluateJavaScript("scrollTo(0, 0); scrollY")
      }
      for (button, name) in zip(buttons, ["close", "minimize", "fullScreen"]) {
        await hover(button.midX, button.midY)
        await ctx.sleep(0.15)
        let hit = content.superview?.hitTest(CGPoint(x: button.midX, y: height - button.midY))
        // The sidebar keeps another group with the same identifiers. Check the actual hit path.
        let target = try ctx.unwrap(hit, "hit at \(name)")
        let path = sequence(first: target, next: \.superview)
        ctx.expect(path.contains { $0.accessibilityIdentifier() == "topbar.trafficLights.\(name)" },
                   "the pointer reaches \(name)", String(describing: type(of: target)))
      }
      ctx.expect(browser.view.convert(browser.view.bounds, to: nil) == page, "the page did not move")
      await hover(180, 120)
      try await ctx.waitUntil("moving away hides the controls", timeout: 3) { groups().isEmpty }
      await hover(1, 20)
      try await ctx.waitUntil("the left edge near the top works too", timeout: 3) { groups().count == 1 }
      await hover(180, 120)
      app.setFocusMode(true)
      ctx.onCleanup { if app.focus.focusMode { app.setFocusMode(false) } }
      try await ctx.waitUntil("Focus hides the sidebar with its address", timeout: 3) {
        groups().isEmpty && !app.layout.showLeftPanel && !app.chrome.topBarShowing
      }
      await hover(content.bounds.midX, 1)
      await ctx.sleep(0.15)
      ctx.expect(!app.chrome.topBarShowing && groups().isEmpty, "Focus keeps the top edge clear")
      await hover(20, 1)
      try await ctx.waitUntil("Focus still offers the island in the corner", timeout: 3) {
        groups().count == 1 && !app.chrome.topBarShowing
      }
      await hover(180, 120)
      app.setFocusMode(false)
      app.setBoolPreference(.stoplightIsland, false)
      try await ctx.waitUntil("turning off restores the right header", timeout: 3) { onRight() }
      app.setBoolPreference(.addressBarInSidebar, false)
      app.setBoolPreference(.stoplightIsland, true)
      try await ctx.waitUntil("a top address keeps its usual controls", timeout: 3) {
        let sets = groups()
        return sets.count == 1 && sets[0][0].minX == TopBar.cardStoplightsInset
      }
    }
  }
}
