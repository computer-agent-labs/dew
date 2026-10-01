import AppKit
import DewCore

/// Liquid Glass frame (request, 2026-09-30): the frame around the cards and the sidebar on it show what's behind
/// the window through glass tinted with the frame colour; with "Liquid Glass" off, the solid frame colour. Focus mode's
/// frame and the mini-windows are glass whatever the setting. Read from window captures with a fixed stand-in desktop
/// under the glass (`StandInDesktopView`), so the result doesn't depend on the real desktop, and it works on a hidden
/// desktop in background mode.
extension UISuites {
  func addLiquidGlassTests(_ s: E2ESuite) {
    s.test("liquid glass: the frame and the sidebar show what's behind the window; off, the solid frame colour",
           requires: [.shellDriver, .captures]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      if !LiquidGlass.isAvailable { try ctx.skip("Liquid Glass needs macOS 26") }
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let previous = app.preferences.liquidGlass
      app.showsStandInDesktop = true
      defer {
        app.setBoolPreference(.liquidGlass, previous)
        app.showsStandInDesktop = false
      }

      /// Frame strips in window coordinates (bottom-left origin): the bottom margin under the main card, the right margin
      /// beside it (above the split-screen handle, which sits in that gutter at mid-height), and the left margin beside the
      /// workspace tiles (the sidebar's column, or the frame without it).
      @MainActor func strips(_ name: String) throws -> [(String, E2ERegion)] {
        let image = try ctx.unwrap(ctx.capture(w, "liquid-glass-\(name)"), "\(name): window capture")
        let width = w.frame.width, height = w.frame.height, scale = CGFloat(image.width) / width
        let rects = [("bottom margin", NSRect(x: width * 0.4, y: 2, width: width * 0.55, height: 4)),
                     ("right margin", NSRect(x: width - 6, y: height * 0.6, width: 4, height: height * 0.3)),
                     ("left margin", NSRect(x: 2, y: height * 0.3, width: 4, height: height * 0.4))]
        return try rects.map { label, rect in
          (label, try ctx.unwrap(E2ERegion(image, rect, windowHeight: height, scale: scale), "\(name): \(label) region"))
        }
      }

      app.setBoolPreference(.liquidGlass, true)
      await ctx.sleep(0.8)
      ctx.expect(app.palette.glassFrame, "the frame is glass with the preference on")
      let glass = try strips("on")

      app.setBoolPreference(.liquidGlass, false)
      await ctx.sleep(0.8)
      ctx.expect(!app.palette.glassFrame, "the frame is solid with the preference off (no relaunch)")
      let solid = try strips("off")
      let frameColour = app.palette.background.srgbRGBA(for: w.effectiveAppearance)
      let expected = E2ECapture.Pixel(r: Int(frameColour.r * 255), g: Int(frameColour.g * 255), b: Int(frameColour.b * 255))

      for ((label, on), (_, off)) in zip(glass, solid) {
        // `dominant` is quantised to steps of 8: a flat colour is within 4 of it, never closer than that by design.
        let onVaries = on.fractionDiffering(fromDominant: 6), offVaries = off.fractionDiffering(fromDominant: 6)
        let changed = on.fractionDiffering(from: off, by: 6)
        ctx.log("\(label): glass \(on.dominant) (\(String(format: "%.0f", onVaries * 100))% off it), solid \(off.dominant), expected \(expected); \(String(format: "%.0f", changed * 100))% changed")
        // The stand-in desktop's vertical stripes show through the glass, blurred, across the bottom margin.
        if label == "bottom margin" {
          ctx.expect(onVaries > 0.2, "\(label): on glass, the stripes behind the window show through", String(format: "%.1f%% off the dominant colour", onVaries * 100))
        }
        ctx.expect(changed > 0.5, "\(label): the glass frame isn't the solid frame", String(format: "%.1f%% of pixels changed", changed * 100))
        ctx.expect(offVaries < 0.02, "\(label): off, the frame is one flat colour", String(format: "%.1f%% off", offVaries * 100))
        // The inactive-window dim (a background-mode run) darkens the whole window a little.
        ctx.expect(off.dominant.close(to: expected, tolerance: app.isKeyWindow ? 10 : 32), "\(label): off, the frame is the frame colour",
                   "frame \(off.dominant), palette \(expected)")
      }
      // The stand-in is blue on the left and warm on the right: the glass follows it, the solid frame doesn't.
      let left = glass[2].1.dominant, right = glass[1].1.dominant
      ctx.expect(!left.close(to: right, tolerance: 16), "on glass, the left and right margins show different parts of what's behind",
                 "left \(left), right \(right)")
    }

    s.test("liquid glass: focus mode's frame is glass with the setting off too (Magic, accent-tinted)",
           requires: [.shellDriver, .captures]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      if !LiquidGlass.isAvailable { try ctx.skip("Liquid Glass needs macOS 26") }
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let (previous, previousScheme) = (app.preferences.liquidGlass, app.preferences.colorScheme)
      app.showsStandInDesktop = true
      app.preferences.colorScheme = .magic
      app.setBoolPreference(.liquidGlass, false)
      defer {
        app.focus.setFocusMode(false)
        app.preferences.colorScheme = previousScheme
        app.setBoolPreference(.liquidGlass, previous)
        app.showsStandInDesktop = false
      }
      app.focus.setFocusMode(true)
      try await ctx.waitUntil("focus mode with the sidebar and the top bar hidden", timeout: 4) {
        app.focus.focusMode && !app.layout.showLeftPanel && !app.layout.currentShowTopBar
      }
      await ctx.sleep(1.2)   // the solid frame fades out (slowSmooth)
      ctx.expect(!app.palette.glassFrame, "the setting is off: the frame isn't glass outside focus mode")
      let image = try ctx.unwrap(ctx.capture(w, "liquid-glass-focus"), "window capture")
      let width = w.frame.width, scale = CGFloat(image.width) / width
      let margin = try ctx.unwrap(E2ERegion(image, NSRect(x: width * 0.2, y: 2, width: width * 0.6, height: 4), windowHeight: w.frame.height,
                                            scale: scale), "bottom margin")
      let varies = margin.fractionDiffering(fromDominant: 6)
      ctx.log("focus mode, setting off: bottom margin \(margin.dominant), \(String(format: "%.0f", varies * 100))% off it")
      ctx.expect(varies > 0.2, "the stripes behind the window show through focus mode's frame", String(format: "%.1f%% off the dominant colour", varies * 100))
    }

    s.test("liquid glass: a mini-window's background is glass, with the setting on or off",
           requires: [.shellDriver, .captures, .fixtures]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      if !LiquidGlass.isAvailable { try ctx.skip("Liquid Glass needs macOS 26") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let previous = app.preferences.liquidGlass
      app.showsStandInDesktop = true
      defer {
        app.setBoolPreference(.liquidGlass, previous)
        app.showsStandInDesktop = false
      }
      let t = try await ctx.workspace(d, "Glass", tree: [("page", [])])
      let page = t["page"]
      let pageID = try ctx.unwrap(UUID(uuidString: page), "page id")
      try await ctx.clickRow(d, w, page)
      let b = try await ctx.readyBrowser(d, w, page, fixtureReady: false)
      await d.e2eOpenMiniWindow(tabID: page)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: page) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: page), "mini-window")
      ctx.env.registerOwnWindow(mini)
      ctx.onCleanup { if d.e2eMiniWindow(tabID: page) != nil { app.effects.miniWindows.close(tabID: pageID) } }
      try await ctx.waitUntil("page shown in the mini-window", timeout: 3) { b.view.window === mini }

      for on in [true, false] {
        app.setBoolPreference(.liquidGlass, on)
        await ctx.sleep(0.8)
        let image = try ctx.unwrap(ctx.capture(mini, "liquid-glass-mini-\(on ? "on" : "off")"), "mini-window capture")
        let width = mini.frame.width, scale = CGFloat(image.width) / width
        // The 8 pt margin under the page card, across the stand-in's stripes.
        let margin = try ctx.unwrap(E2ERegion(image, NSRect(x: 20, y: 2, width: width - 40, height: 4), windowHeight: mini.frame.height,
                                              scale: scale), "bottom margin")
        let varies = margin.fractionDiffering(fromDominant: 6)
        ctx.log("setting \(on ? "on" : "off"): mini-window bottom margin \(margin.dominant), \(String(format: "%.0f", varies * 100))% off it")
        ctx.expect(varies > 0.2, "setting \(on ? "on" : "off"): the stripes behind the mini-window show through its background",
                   String(format: "%.1f%% off the dominant colour", varies * 100))
      }
    }
  }
}
