#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The selected page's pill is embossed like a favorite tile (`EmbossedEdges`): a thin light inside its top edge, a
/// soft shadow past its bottom and
/// right edges and none above it. The shadow isn't cut off by the row (`NSTableRowView` clips) or by the list's scroll
/// view (it has room on its sides). Each check compares the same pixels with the page selected and with another page
/// selected, so the glass and what's behind it cancel out. In a light sidebar, Magic's light frames included, the light is
/// subtle and takes the page's color: well short of white, and as tinted as the pill under it.
extension UISuites {
  func addSidebarEmbossTests(_ s: E2ESuite) {
    s.test("sidebar: the selected page is embossed like an applet tile (inner light, shadow past its bottom and right edges)",
           requires: [.shellDriver, .captures, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      // At 2x on the host's Retina screen when the run asks for it (`DEW_E2E_PIXEL_2X=1`); nothing otherwise.
      try await PixelScreen.moveToTwoX(w, ctx)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      // Compare shadows against the same frame color. Magic changes it when the other page finishes loading.
      let previousScheme = app.preferences.colorScheme
      app.preferences.colorScheme = .light
      app.updatePalette()
      defer { app.preferences.colorScheme = previousScheme; app.updatePalette() }
      // Two rows apart, so the other page's own emboss is nowhere near the pixels read around this one.
      let t = try await ctx.workspace(d, "Emboss", tree: [("page", []), ("middle", []), ("other", [])])
      let page = try ctx.unwrap(UUID(uuidString: t["page"]).flatMap(app.library.tab(withID:)), "page")
      let other = try ctx.unwrap(UUID(uuidString: t["other"]).flatMap(app.library.tab(withID:)), "other page")
      try await embossPointerOffSidebar(ctx, app, w)

      var last: EmbossSample?, previous: EmbossSample?
      /// A sample that matches `condition` and the one before it: nothing around the row is still changing (the new
      /// workspace's wallpaper cross-fade darkens the whole sidebar for a moment).
      @MainActor func settled(_ condition: (EmbossSample) -> Bool) -> Bool {
        guard let s = EmbossSample(d, w, tabID: page.id.uuidString) else { return false }
        previous = last
        last = s
        guard let p = previous, condition(s) else { return false }
        return zip(s.values, p.values).allSatisfy { abs($0 - $1) < 1.5 }
      }

      app.actions.goToTab(page)
      try await embossPillFilled(ctx, w, page)
      ctx.expect(await ctx.poll(timeout: 3, interval: 0.15) { settled { $0.lift >= 8 } },
                 "selected: a light inside the pill's top edge", "\(String(describing: last))")
      let selected = try ctx.unwrap(last, "sample while selected")
      ctx.capture(w, "emboss-selected")
      expectSubtleTintedLight(ctx, selected)
      app.actions.goToTab(other)
      ctx.expect(await ctx.poll(timeout: 3, interval: 0.15) { settled { abs($0.lift) < 6 } },
                 "another page selected: no light", "\(String(describing: last))")
      let unselected = try ctx.unwrap(last, "sample while another page is selected")
      ctx.log("selected: \(selected); unselected: \(unselected)")

      // The shadow, shifted down and right: darker than the same spot unselected (by a share of it: 11.5 % black in a light
      // sidebar, 45 % in a dark one). 1 pt right of the pill is past the rows' right edge, where the scroll view cut it
      // off; 2.5 pt below it is past the row's own 2 pt, where the row view cut it off. There the shadow is its faint tail:
      // on a 1x screen (a test Mac's) the point's pixel is the one 2 to 3 pt below, 3 levels darker in a light sidebar
      // (luminance from 0.5 pt down in 0.5 pt steps: 196, 202, 202, 208, 208, 210, over 211): 1 % of the spot, where a
      // cut-off shadow is 0. At 2x it's the pixel 2.5 to 3 pt below, with the same margin (208 over 211).
      func darker(_ s: Double, than u: Double, by share: Double) -> Bool { u - s >= max(1.5, u * share) }
      ctx.expect(darker(selected.below1, than: unselected.below1, by: 0.03), "a shadow 1 pt below the pill", "\(selected) vs \(unselected)")
      ctx.expect(darker(selected.right1, than: unselected.right1, by: 0.03), "a shadow 1 pt right of the pill", "\(selected) vs \(unselected)")
      ctx.expect(darker(selected.below25, than: unselected.below25, by: 0.01), "…and 2.5 pt below it, in the next row",
                 "\(selected) vs \(unselected)")
      // Above it, 2 pt up. The first pixel above isn't read: the blur leaves a faint row there, meant to be there (4 levels
      // darker at 1x, 3 and 2 in the first two at 2x). 2 pt up the shadow has faded to 1 level at 1x and 0 at 2x; one that
      // didn't fall (no offset down) would be 4 and 3 there, and one cast upward 10 and 12.
      ctx.expect(abs(unselected.above2 - selected.above2) < 2, "no shadow 2 pt above the pill", "\(selected) vs \(unselected)")
    }

    // A reported case: Magic turns a
    // pastel page color into a light frame. The page's colors go in as its own live state (the palette's updates keep
    // them): the report's light green frame and tan accent. Magic shows a light page's color under a light system
    // only (under a dark one it's the dark static background), so the palette is told the system is light.
    s.test("sidebar: in a light Magic frame the selected page's light is subtle and takes the page's color",
           requires: [.shellDriver, .captures, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      // At 2x on the host's Retina screen when the run asks for it (`DEW_E2E_PIXEL_2X=1`); nothing otherwise.
      try await PixelScreen.moveToTwoX(w, ctx)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let (previousScheme, systemIsDark) = (app.preferences.colorScheme, app.palette.systemIsDark)
      app.colorScheme = .magic
      app.palette.systemIsDark = false
      defer { app.palette.systemIsDark = systemIsDark; app.colorScheme = previousScheme }
      let t = try await ctx.workspace(d, "Emboss Magic", tree: [("page", [])])
      let page = try ctx.unwrap(UUID(uuidString: t["page"]).flatMap(app.library.tab(withID:)), "page")
      app.actions.goToTab(page)
      _ = try await ctx.readyBrowser(d, w, t["page"], fixtureReady: false)
      await ctx.sleep(1)   // the page's own colors arrive after it shows
      let top = try ctx.unwrap(RGBA(hex: "C9DBA9"), "frame color"), theme = try ctx.unwrap(RGBA(hex: "D9874A"), "accent")
      page.liveState.pageTopColor = top
      page.liveState.themeColor = theme
      page.liveState.pageBackgroundColor = top
      try await ctx.waitUntil("Magic chose a light window from the page's color", timeout: 3) {
        app.palette.appliedPage?.sampledTop == top && app.palette.preferredColorScheme == .light && !w.effectiveAppearance.isDark
      }
      try await embossPointerOffSidebar(ctx, app, w)
      var last: EmbossSample?
      ctx.expect(await ctx.poll(timeout: 3, interval: 0.15) {
        guard let s = EmbossSample(d, w, tabID: page.id.uuidString) else { return false }
        defer { last = s }
        return s.lift >= 6 && last.map { zip(s.values, $0.values).allSatisfy { abs($0 - $1) < 1.5 } } == true
      }, "selected: a light inside the pill's top edge", "\(String(describing: last))")
      let selected = try ctx.unwrap(last, "sample while selected")
      ctx.capture(w, "emboss-magic-light")
      ctx.log("magic light frame: \(selected)")
      expectSubtleTintedLight(ctx, selected)
    }

    // Light's bottom rim on the page rows, in dark mode as well: the key's foot,
    // a line pressed in along the selected pill's bottom (`KeyEdge.darkFoot`), in light and dark. The face is flat, so
    // without the foot its bottom band reads as its middle.
    s.test("sidebar: the selected page row's face has the key's foot along its bottom, in light and dark",
           requires: [.shellDriver, .captures, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let previousScheme = app.preferences.colorScheme
      defer { app.preferences.colorScheme = previousScheme; app.updatePalette() }
      let t = try await ctx.workspace(d, "Foot", tree: [("page", []), ("middle", []), ("other", [])])
      let page = try ctx.unwrap(UUID(uuidString: t["page"]).flatMap(app.library.tab(withID:)), "page")
      try await embossPointerOffSidebar(ctx, app, w)
      app.actions.goToTab(page)
      try await embossPillFilled(ctx, w, page)

      for scheme in [ColorSchemeSetting.light, .dark] {
        app.preferences.colorScheme = scheme
        app.updatePalette()
        /// The face's luminance in its middle and 1 pt above its bottom, about two thirds of the way along (clear of the
        /// favicon and the title's end); nil until two grabs agree on a face of the scheme's own (light over 128, dark
        /// under it), so two stale grabs from before the switch don't count.
        var last: (middle: Double, foot: Double)?
        var settled: (middle: Double, foot: Double)?
        ctx.expect(await ctx.poll(timeout: 4, interval: 0.2) {
          guard let row = d.e2eSidebarRowFrame(tabID: page.id.uuidString), let image = E2ECapture.windowImage(w) else { return false }
          let scale = CGFloat(image.width) / w.frame.width
          let top = w.frame.height - row.maxY + RowSize.pillInset
          let x = row.minX + row.width * 0.62
          @MainActor func luma(_ y: CGFloat) -> Double? {
            E2ECapture.pixel(image, atTopLeftPoint: CGPoint(x: x, y: y), scale: scale).map(EmbossSample.luminance)
          }
          guard let middle = luma(top + RowSize.pill / 2), let foot = luma(top + RowSize.pill - 1) else { return false }
          defer { last = (middle, foot) }
          guard (middle > 128) == (scheme == .light), let l = last, abs(l.middle - middle) < 1, abs(l.foot - foot) < 1 else {
            return false
          }
          settled = (middle, foot)
          return true
        }, "\(scheme): the selected pill settled", "\(String(describing: last))")
        ctx.capture(w, "foot-\(scheme)")
        let s = try ctx.unwrap(settled, "\(scheme) sample")
        ctx.log("\(scheme): middle \(s.middle), 1 pt above the bottom \(s.foot)")
        ctx.expect(s.middle - s.foot >= 3, "\(scheme): a darker line along the face's bottom (the key's foot)", "\(s)")
      }
    }

    // The row's drag gesture takes the mouse down from its button, so the button never reports a press; the row
    // tracks it itself, for a click and a tap alike. The press is a key's (from emboss to flat and back), not a pill
    // pushed in on itself.
    s.test("sidebar: a page row's pill presses in like a key while the mouse is down on it and comes back up on release",
           requires: [.shellDriver, .captures, .fixtures]) { ctx in
      let (d, w, app, page, point) = try await pressSetup(ctx, "Press")
      let hovered = try ctx.unwrap(PillEdges(d, w, tabID: page.id.uuidString), "hovered")
      let press = await E2EDragGesture.begin(at: point, in: w, hold: 0.4)
      let held = try ctx.unwrap(PillEdges(d, w, tabID: page.id.uuidString), "held")
      ctx.capture(w, "press-held")
      await press.release()
      try await ctx.waitUntil("the click still selects the page", timeout: 2) { app.currentWorkspace?.primaryTab === page }
      await ctx.sleep(0.6)
      let released = try ctx.unwrap(PillEdges(d, w, tabID: page.id.uuidString), "released")
      ctx.log("hovered \(hovered); held \(held); released \(released)")
      // Hovered, a flat glow; held, still flat, its face a step stronger; released (selected), raised on its shadow.
      ctx.expect(abs(held.face - hovered.face) >= 3, "held: the pill's face changes", "hovered \(hovered), held \(held)")
      ctx.expect(abs(held.below - hovered.below) < 2, "hovered and held: no shadow under it", "hovered \(hovered), held \(held)")
      ctx.expect(held.below - released.below >= 3, "released: it's up, its shadow under it", "held \(held), released \(released)")
    }

    s.test("sidebar: a tap on a page row (mouse up right after mouse down) shows the press too",
           requires: [.shellDriver, .captures, .fixtures]) { ctx in
      let (d, w, app, page, point) = try await pressSetup(ctx, "Tap")
      let hovered = try ctx.unwrap(PillEdges(d, w, tabID: page.id.uuidString), "hovered")
      if let down = E2EInput.mouseEvent(.leftMouseDown, at: point, in: w) { E2EInput.dispatch(down) }
      await E2EInput.settle(0.01)
      if let up = E2EInput.mouseEvent(.leftMouseUp, at: point, in: w, pressure: 0) { E2EInput.dispatch(up) }
      // Pressed: flat (nothing under it), its face changed; let go, it rises on its shadow.
      var pressedFace: Double?
      let start = Date()
      while Date().timeIntervalSince(start) < 0.3 {
        if let s = PillEdges(d, w, tabID: page.id.uuidString) {
          if abs(s.below - hovered.below) < 2, abs(s.face - hovered.face) >= 3 { pressedFace = s.face }
        }
        await E2EInput.settle(0.01)
      }
      ctx.expect(pressedFace != nil, "the tap pressed the pill in for a moment", "hovered \(hovered), pressed \(String(describing: pressedFace))")
      try await ctx.waitUntil("the tap selects the page", timeout: 2) { app.currentWorkspace?.primaryTab === page }
    }

    // The raised parts' top light and the key's edges are drawn once for a sample of the shape (its corners and a column
    // or row between them) and stretched to it (`Emboss.lightSlice`, `KeyEdge`): stretched as the layer stretches them,
    // they match the same shape drawn whole, pixel for pixel. A sample too short for its corners drew them tighter (a
    // continuous corner is capped at a third of its rect's height), and one in whole points put a fractional shape's far
    // corner part of a pixel off. Each stretched picture is attached (`emboss-<case>.png`).
    s.test("sidebar: the raised parts' light and key edges, stretched from a sample, match them drawn whole", requires: []) { ctx in
      // Width, height, corner radius, a field's bottom light, a round face.
      let lights: [(String, CGSize, CGFloat, Double, Bool)] = [
        ("pill", CGSize(width: 220, height: 36), 10, 0, false),
        ("pill-fractional", CGSize(width: 220.5, height: 36), 10, 0, false),
        ("pill-quarter", CGSize(width: 300.25, height: 44), 10, 0, false),
        ("tile", CGSize(width: 64, height: 52), 12, 0, false),
        ("panel-r12", CGSize(width: 240, height: 100), 12, 0, false),
        ("panel-r20", CGSize(width: 240, height: 100), 20, 0, false),
        ("field", CGSize(width: 200, height: 30), 8, 0.35, false),
        ("field-tall", CGSize(width: 200.5, height: 80.5), 15, 0.35, false),
        ("bubble", CGSize(width: 30, height: 30), 15, 0, true),
      ]
      let keys: [(String, CGSize, CGFloat)] = [
        ("key", CGSize(width: 220, height: 36), 10), ("key-fractional", CGSize(width: 220.5, height: 36), 10),
        ("key-quarter", CGSize(width: 120.25, height: 30), 8),
      ]
      for scale in [CGFloat(1), 2] {
        for dark in [false, true] {
          for (name, size, radius, bottom, circular) in lights {
            let label = "light-\(name)-\(dark ? "dark" : "light")-\(Int(scale))x"
            let wholePixels = try ctx.unwrap(Emboss.lightImage(size: size, cornerRadius: radius, dark: dark, scale: scale, rim: nil,
                                                               bottom: bottom, cached: false, circular: circular)
              .flatMap(EmbossPixels.init), "\(label): drawn whole")
            let slice = try ctx.unwrap(Emboss.lightSlice(for: size, cornerRadius: radius, dark: dark, scale: scale, rim: nil,
                                                         bottom: bottom, circular: circular), "\(label): its slice")
            let stretched = try ctx.unwrap(EmbossPixels(slice.image).map {
              $0.stretched(center: slice.center, across: slice.stretchesAcross, down: slice.stretchesDown,
                           width: wholePixels.width, height: wholePixels.height)
            }, "\(label): its slice's pixels")
            ctx.expect(stretched.differs(from: wholePixels) == nil, "\(label): the slice stretched is the light drawn whole",
                       stretched.differs(from: wholePixels) ?? "")
            if let png = stretched.png { _ = ctx.attach(png, name: "emboss-\(label).png", allowedWhenPrivate: true) }
          }
          for (name, size, radius) in keys {
            for side in [true, false] {
              let label = "\(name)-\(side ? "side" : "foot")-\(dark ? "dark" : "light")-\(Int(scale))x"
              let drawn = KeyEdge.forTesting(side: side, size: size, cornerRadius: radius, dark: dark, scale: scale)
              let wholePixels = try ctx.unwrap(drawn.whole.flatMap(EmbossPixels.init), "\(label): drawn whole")
              let slice = try ctx.unwrap(drawn.slice, "\(label): its slice")
              let stretched = try ctx.unwrap(EmbossPixels(slice.image).map {
                $0.stretched(center: slice.center, across: slice.stretchesAcross, down: false,
                             width: wholePixels.width, height: wholePixels.height)
              }, "\(label): its slice's pixels")
              ctx.expect(stretched.differs(from: wholePixels) == nil, "\(label): the slice stretched is the edge drawn whole",
                         stretched.differs(from: wholePixels) ?? "")
              if let png = stretched.png { _ = ctx.attach(png, name: "emboss-\(label).png", allowedWhenPrivate: true) }
            }
          }
        }
      }
    }

    // Speed: a progress step of a loading page reaches only the highlighted row's fill
    // (`TabRowLoadFill`), which glides to it with the same spring; the row itself and its pill closure don't redraw, and a
    // page loading in a row that isn't highlighted redraws only its (full) fill. Steps are written straight into the pages'
    // load state (the engine quiet: fixture pages already loaded), 20 of them, 50 ms apart, on the selected page and on
    // another. With `DEW_LOADING_SPRING_EVERY_TICK=1` (the old path) the counts are logged, not checked.
    s.test("sidebar: a loading page's progress steps redraw only its pill fill, not its row", requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Loading fill", tree: [("page", []), ("middle", []), ("other", [])])
      let page = try ctx.unwrap(UUID(uuidString: t["page"]).flatMap(app.library.tab(withID:)), "page")
      let other = try ctx.unwrap(UUID(uuidString: t["other"]).flatMap(app.library.tab(withID:)), "other page")
      app.actions.goToTab(page)
      // The selected page's own load done first (its browser is made once it's shown, so right after the pick it can
      // still be "not loaded"): an engine load or content update that comes after the steps below are written puts the
      // page's real state back (seen: the pill full, 1.0, as the fixture's load finished 0.5 s after the test's write).
      _ = try await ctx.readyBrowser(d, w, page.id.uuidString)
      try await ctx.waitUntil("the page selected and both loaded", timeout: 10) {
        app.currentWorkspace?.primaryTab === page && page.liveState.loadState == .loaded(nil) && page.liveState.mainContentLoadedAt != nil
          && !other.liveState.loadState.isLoading
      }
      try await embossPointerOffSidebar(ctx, app, w)
      await ctx.sleep(0.5)
      let tabs = [page, other]
      let saved = tabs.map { ($0.liveState.loadState, $0.liveState.mainContentLoadedAt) }
      ctx.onCleanup {
        for (tab, s) in zip(tabs, saved) { tab.liveState.loadState = s.0; tab.liveState.mainContentLoadedAt = s.1 }
        TabRowCounters.rows = nil
        TabRowCounters.backgrounds = nil
        TabRowCounters.fills = nil
        SidebarCellCounters.distinct = nil
      }
      // Loading, main content not in yet: the pill shows the progress.
      for tab in tabs {
        tab.liveState.mainContentLoadedAt = nil
        tab.liveState.loadState = .loading(0.05)
      }
      await ctx.sleep(0.5)
      try ctx.require(page.liveState.displayedLoadProgress < 1, "the selected pill shows the load",
                      "\(page.liveState.displayedLoadProgress): loading \(page.liveState.loadState.isLoading) at \(page.liveState.loadState.progress), "
                      + "main content in \(page.liveState.mainContentLoadedAt != nil)")

      TabRowCounters.rows = [:]
      TabRowCounters.backgrounds = [:]
      TabRowCounters.fills = [:]
      SidebarCellCounters.distinct = []
      let layouts0 = SidebarCellCounters.layouts, roots0 = SidebarCellCounters.rootLayouts
      let steps = 20
      for i in 1...steps {
        let p = 0.05 + 0.9 * Double(i) / Double(steps + 1)
        for tab in tabs { tab.liveState.loadState = .loading(p) }
        await ctx.sleep(0.05)
        if i == steps / 2 { ctx.capture(w, "loading-fill-halfway") }
      }
      await ctx.sleep(0.3)   // the last spring settles
      @MainActor func n(_ counts: [UUID: Int]?, _ tab: BrowserTab) -> Int { counts?[tab.id] ?? 0 }
      let rows = (n(TabRowCounters.rows, page), n(TabRowCounters.rows, other))
      let pills = (n(TabRowCounters.backgrounds, page), n(TabRowCounters.backgrounds, other))
      let fills = (n(TabRowCounters.fills, page), n(TabRowCounters.fills, other))
      let rowViews = SidebarCellCounters.distinct?.count ?? 0
      let layouts = SidebarCellCounters.layouts - layouts0, roots = SidebarCellCounters.rootLayouts - roots0
      ctx.log("\(steps) steps: row bodies selected \(rows.0) other \(rows.1); pill closures \(pills.0) / \(pills.1); "
              + "fills \(fills.0) / \(fills.1); row views laid out \(rowViews) (\(layouts) layouts); root layouts \(roots)")
      ctx.metric("ui.sidebar.loading_step.row_bodies", Double(rows.0 + rows.1) / Double(steps), unit: "per step")
      ctx.metric("ui.sidebar.loading_step.pill_closures", Double(pills.0 + pills.1) / Double(steps), unit: "per step")
      ctx.metric("ui.sidebar.loading_step.root_layouts", Double(roots) / Double(steps), unit: "per step")
      if !TabRow.loadingSpringEveryTick {
        // A step or two of slack for anything else that came by (the window's own updates).
        ctx.expect(rows.0 <= 2 && rows.1 <= 2, "no row redrew for the steps", "selected \(rows.0), other \(rows.1)")
        ctx.expect(pills.0 <= 2 && pills.1 <= 2, "no pill closure redrew for the steps", "selected \(pills.0), other \(pills.1)")
        // The look: the selected fill followed the steps (two steps may fold into one frame).
        ctx.expect(fills.0 >= steps / 2, "the selected page's fill followed the steps", "\(fills.0) of \(steps)")
      }
      // Done: the fill is full.
      for tab in tabs { tab.liveState.loadState = .loaded(nil) }
      try await ctx.waitUntil("loaded: the pill is full", timeout: 2) { page.liveState.displayedLoadProgress == 1 }
      await ctx.sleep(0.3)
      ctx.capture(w, "loading-fill-done")
    }
  }
}

/// A dark sidebar (the deepest shadow) with another page selected, the pointer resting on `page`'s row (hovered, a flat glow).
@MainActor private func pressSetup(_ ctx: E2EContext, _ name: String) async throws
  -> (any E2EShellDriving, NSWindow, AppState, BrowserTab, NSPoint) {
  let (d, w) = try await ctx.shell()
  let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
  let previousScheme = app.preferences.colorScheme
  app.preferences.colorScheme = .dark
  app.updatePalette()
  ctx.onCleanup { app.preferences.colorScheme = previousScheme; app.updatePalette() }
  let t = try await ctx.workspace(d, name, tree: [("page", []), ("middle", []), ("other", [])])
  let page = try ctx.unwrap(UUID(uuidString: t["page"]).flatMap(app.library.tab(withID:)), "page")
  let other = try ctx.unwrap(UUID(uuidString: t["other"]).flatMap(app.library.tab(withID:)), "other page")
  app.actions.goToTab(other)
  let row = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: page.id.uuidString), "the page's row")
  let point = NSPoint(x: row.minX + 70, y: row.midY)
  await E2EInput.hover(to: point, in: w)
  try await ctx.waitUntil("the row hovered", timeout: 2) { app.currentWorkspace?.liveState.hoveringTab === page }
  await ctx.sleep(0.5)
  return (d, w, app, page, point)
}

/// Luminance across the middle of a page's pill: 1 pt inside its top edge (its light when raised), its face under the
/// words, and 1 pt under its
/// bottom edge (its shadow when raised, the pill itself when pressed down onto it).
private struct PillEdges: CustomStringConvertible {
  var top, face, below: Double
  var description: String { String(format: "top %.1f face %.1f below %.1f", top, face, below) }

  @MainActor init?(_ d: any E2EShellDriving, _ w: NSWindow, tabID: String) {
    guard let row = d.e2eSidebarRowFrame(tabID: tabID), let image = E2ECapture.windowImage(w) else { return nil }
    let scale = CGFloat(image.width) / w.frame.width
    let pillTop = w.frame.height - row.maxY + RowSize.pillInset
    func band(_ y: CGFloat) -> Double? {
      let pixels = stride(from: row.midX - 40, through: row.midX + 40, by: 20)
        .compactMap { E2ECapture.pixel(image, atTopLeftPoint: CGPoint(x: $0, y: y), scale: scale) }
      guard !pixels.isEmpty else { return nil }
      return pixels.map { 0.299 * Double($0.r) + 0.587 * Double($0.g) + 0.114 * Double($0.b) }.reduce(0, +) / Double(pixels.count)
    }
    guard let top = band(pillTop + 1), let face = band(pillTop + RowSize.pill - 5), let below = band(pillTop + RowSize.pill + 1) else { return nil }
    self.top = top
    self.face = face
    self.below = below
  }
}

/// The pointer off the sidebar (a hovered row is tinted), and no row left hovered. In background mode it's the test's own
/// (`E2EVirtualPointer`), where the test before may have left it over a row.
@MainActor private func embossPointerOffSidebar(_ ctx: E2EContext, _ app: AppState, _ w: NSWindow) async throws {
  if NSApp.isActive || E2EBackground.enabled, let content = w.contentView {
    await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)
  }
  try await ctx.waitUntil("no row hovered", timeout: 2) { app.currentWorkspace?.liveState.hoveringTab == nil }
}

/// The selected `page` loaded and its pill's fill at its full width, at rest. While the page loads, the fill covers only
/// part of the pill (`TabRow.loadFillRect`, from 23 %), so a pixel read past it is the sidebar's, not the pill's.
@MainActor private func embossPillFilled(_ ctx: E2EContext, _ w: NSWindow, _ page: BrowserTab) async throws {
  try await ctx.waitUntil("the selected page loaded, its pill full and at rest", timeout: 10) {
    guard page.liveState.loadState == .loaded(nil), page.liveState.displayedLoadProgress == 1,
          let row = w.contentView.flatMap({ content in
            UISuites.firstDescendant(of: TabRow.self, in: content) { !$0.isPreview && $0.window === w && $0.tab === page }
          }) else { return false }
    let drawn = row.drawnForTesting
    return drawn.fillCurrent && !drawn.motions.contains { $0.hasPrefix("StillLayer.") }
  }
}

/// A light sidebar's light, subtle and blended with the page's color: along the top it lifts the pill toward white by
/// well under the old white light's ~85 % of the way, and keeps a good part of the pill's tint (the old one was a white
/// line: a tenth of it). It's lit from straight above (design rule G2), so nothing runs down the right side, where the
/// old light did: there the edge reads as the pill 4 pt in, within the level or so its antialiasing and rounding give.
@MainActor private func expectSubtleTintedLight(_ ctx: E2EContext, _ s: EmbossSample) {
  let (light, inside) = (s.lightPixel, s.insidePixel)
  let lift = EmbossSample.luminance(light) - EmbossSample.luminance(inside)
  let room = 255 - EmbossSample.luminance(inside)
  ctx.expect(lift > 0 && lift <= 0.72 * room, "top: the light lifts the pill part of the way to white, subtly",
             "lift \(String(format: "%.1f", lift)) of \(String(format: "%.1f", room)): \(light) over \(inside)")
  ctx.expect(Double(EmbossSample.spread(light)) >= 0.25 * Double(EmbossSample.spread(inside)),
             "top: the light keeps the pill's color", "\(light) over \(inside)")
  let side = EmbossSample.luminance(s.rightLightPixel) - EmbossSample.luminance(s.rightInsidePixel)
  ctx.expect(abs(side) < 3, "right side: no light down it, only along the top",
             "lift \(String(format: "%.1f", side)): \(s.rightLightPixel) over \(s.rightInsidePixel)")
}

/// Pixels in and around a page's pill (36 pt, 2 pt down its 40 pt row, as wide as the row), from one capture: the light
/// inside its top edge (0.25 pt in), the same spot inside its right side (where no light should be), the pill 4 pt
/// further in from each, and the shadow's spots outside it.
private struct EmbossSample: CustomStringConvertible {
  var lightPixel, insidePixel, rightLightPixel, rightInsidePixel: E2ECapture.Pixel
  var above2, below1, below25, right1: Double

  static func luminance(_ p: E2ECapture.Pixel) -> Double { 0.299 * Double(p.r) + 0.587 * Double(p.g) + 0.114 * Double(p.b) }
  /// Its tint: how far apart its channels are (0 for white or gray).
  static func spread(_ p: E2ECapture.Pixel) -> Int { max(p.r, p.g, p.b) - min(p.r, p.g, p.b) }

  /// How much brighter the light is than the pill under it.
  var lift: Double { Self.luminance(lightPixel) - Self.luminance(insidePixel) }
  var values: [Double] {
    [Self.luminance(lightPixel), Self.luminance(insidePixel), Self.luminance(rightLightPixel), Self.luminance(rightInsidePixel),
     above2, below1, below25, right1]
  }
  var description: String {
    String(format: "light %@ inside %@ right %@ / %@ above (2 pt) %.1f below %.1f / %.1f right %.1f", lightPixel.description,
           insidePixel.description, rightLightPixel.description, rightInsidePixel.description, above2, below1, below25, right1)
  }

  @MainActor init?(_ d: any E2EShellDriving, _ w: NSWindow, tabID: String) {
    guard let row = d.e2eSidebarRowFrame(tabID: tabID), let image = E2ECapture.windowImage(w) else { return nil }
    let scale = CGFloat(image.width) / w.frame.width
    let top = w.frame.height - row.maxY + RowSize.pillInset
    let bottom = top + RowSize.pill, midY = top + RowSize.pill / 2
    func px(_ x: CGFloat, _ y: CGFloat) -> E2ECapture.Pixel? { E2ECapture.pixel(image, atTopLeftPoint: CGPoint(x: x, y: y), scale: scale) }
    guard let light = px(row.midX, top + 0.25), let inside = px(row.midX, top + 4),
          let rightLight = px(row.maxX - 0.25, midY), let rightInside = px(row.maxX - 4, midY),
          let above2 = px(row.midX, top - 2), let below1 = px(row.midX, bottom + 1), let below25 = px(row.midX, bottom + 2.5),
          let right1 = px(row.maxX + 1, midY) else { return nil }
    lightPixel = light; insidePixel = inside; rightLightPixel = rightLight; rightInsidePixel = rightInside
    self.above2 = Self.luminance(above2); self.below1 = Self.luminance(below1); self.below25 = Self.luminance(below25)
    self.right1 = Self.luminance(right1)
  }
}

/// A picture's premultiplied RGBA bytes, top row first.
private struct EmbossPixels {
  let width: Int
  let height: Int
  var bytes: [UInt8]

  init(width: Int, height: Int, bytes: [UInt8]) {
    self.width = width
    self.height = height
    self.bytes = bytes
  }

  init?(_ image: CGImage) {
    let (width, height) = (image.width, image.height)
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
      guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawn else { return nil }
    self.init(width: width, height: height, bytes: bytes)
  }

  /// Stretched to `width` × `height` as a layer stretches its contents past `contentsCenter`: the caps as they are, the
  /// middle column (row) repeated. Rows past the picture's own (a light trimmed to its depth) are clear.
  func stretched(center: CGRect, across: Bool, down: Bool, width: Int, height: Int) -> EmbossPixels {
    let left = Int((center.minX * CGFloat(self.width)).rounded()), right = self.width - Int((center.maxX * CGFloat(self.width)).rounded())
    let top = Int((center.minY * CGFloat(self.height)).rounded()), bottom = self.height - Int((center.maxY * CGFloat(self.height)).rounded())
    func source(_ i: Int, _ length: Int, _ own: Int, _ low: Int, _ high: Int, _ stretches: Bool) -> Int? {
      guard stretches else { return i < own ? i : nil }
      if i < low { return i }
      if i >= length - high { return own - (length - i) }
      return low
    }
    var out = [UInt8](repeating: 0, count: width * height * 4)
    for y in 0..<height {
      guard let sy = source(y, height, self.height, top, bottom, down) else { continue }
      for x in 0..<width {
        guard let sx = source(x, width, self.width, left, right, across) else { continue }
        for c in 0..<4 { out[(y * width + x) * 4 + c] = bytes[(sy * self.width + sx) * 4 + c] }
      }
    }
    return EmbossPixels(width: width, height: height, bytes: out)
  }

  /// nil when every channel is within 1 of `other`'s; otherwise how many pixels differ, by how much at most, and where.
  func differs(from other: EmbossPixels) -> String? {
    guard width == other.width, height == other.height else { return "\(width)×\(height) against \(other.width)×\(other.height)" }
    var count = 0, worst = 0, at = (0, 0)
    for i in 0..<(width * height) {
      let d = (0..<4).map { abs(Int(bytes[i * 4 + $0]) - Int(other.bytes[i * 4 + $0])) }.max() ?? 0
      guard d > 1 else { continue }
      count += 1
      if d > worst { worst = d; at = (i % width, i / width) }
    }
    return count == 0 ? nil : "\(count) pixels differ, at most by \(worst) (at x \(at.0), y \(at.1) of \(width)×\(height))"
  }

  var png: Data? {
    var bytes = self.bytes
    return bytes.withUnsafeMutableBytes { buffer -> Data? in
      guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            let image = context.makeImage() else { return nil }
      return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
  }
}
