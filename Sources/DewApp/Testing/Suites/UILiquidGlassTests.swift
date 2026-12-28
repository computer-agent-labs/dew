#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Liquid Glass frame: the frame around the cards and the sidebar on it show what's behind
/// the window through glass filled with the frame color (85 % in a dark window, 65 % in a light one), on macOS 26 with
/// no setting; the solid frame color in full screen and on macOS 15 (`AppState.forcesSolidFrame` here).
/// Focus mode's frame and the mini-windows are glass on the solid frame too. Read from window captures with a fixed stand-in desktop
/// under the glass (`StandInDesktopView`), so the result doesn't depend on the real desktop, and it works on a hidden
/// desktop in background mode.
extension UISuites {
  func addLiquidGlassTests(_ s: E2ESuite) {
    // Not "full screen" in the name: background mode skips those (`E2EBackground`).
    s.test("liquid glass: the frame and the sidebar show what's behind the window, with no setting; the solid frame is the frame color",
           requires: [.shellDriver, .captures]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      if !LiquidGlass.isAvailable { try ctx.skip("Liquid Glass needs macOS 26") }
      if MaxGlass.drawsFlat { try ctx.skip("our flat color shows here (Reduce Transparency, or a macOS ours can't draw on): no glass to see through") }
      if MaxGlass.increasesContrast { try ctx.skip("Increase Contrast veils the glass (B's look): the Increase Contrast test checks it") }
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let previousScheme = app.preferences.colorScheme
      app.showsStandInDesktop = true
      // Light: 35 % of what's behind shows through (15 % on a dark window, too little to tell the margins apart).
      app.colorScheme = .light
      defer {
        app.forcesSolidFrame = false
        app.colorScheme = previousScheme
        app.showsStandInDesktop = false
      }

      /// Frame strips in window coordinates (bottom-left origin): the bottom margin under the main card, the right margin
      /// beside it (above the split-screen handle, which sits in that gutter at mid-height), and the left margin beside the
      /// workspace tiles (the sidebar's column, or the frame without it). The bottom and right ones are the margin's outer
      /// 2 pt, 5 to 7 pt from the card, where its levitation shadow has all but faded (at most 2.5 % / 0.6 % black).
      @MainActor func stripRects() -> [(String, NSRect)] {
        let width = w.frame.width, height = w.frame.height
        return [("bottom margin", NSRect(x: width * 0.4, y: 1, width: width * 0.55, height: 2)),
                ("right margin", NSRect(x: width - 3, y: height * 0.6, width: 2, height: height * 0.3)),
                ("left margin", NSRect(x: 2, y: height * 0.3, width: 4, height: height * 0.4))]
      }
      @MainActor func strips(_ name: String) throws -> [(String, E2ERegion)] {
        let image = try ctx.unwrap(ctx.capture(w, "liquid-glass-\(name)"), "\(name): window capture")
        let width = w.frame.width, height = w.frame.height, scale = CGFloat(image.width) / width
        return try stripRects().map { label, rect in
          (label, try ctx.unwrap(E2ERegion(image, rect, windowHeight: height, scale: scale), "\(name): \(label) region"))
        }
      }

      try await self.waitAppearance(ctx, in: w, dark: false)
      ctx.expect(app.palette.glassFrame, "the frame is glass on macOS 26, with no setting")
      // Max glass's desktop-picture glass (F, `--dew-glass-backdrop=wallpaper`, its default) never shows what's
      // behind the window: its frame glass is clear over the desktop picture, blurred and colored once, in a layer under
      // everything in the window (`MaxGlassWallpaperView`). An in-window stand-in would sit on that picture and show sharp
      // through the clear glass, so F's arm takes the stand-in away and checks what F promises instead: the frame shows the
      // glazed desktop picture laid under it (`desktopPicture` below). Apple's glass and live glass keep the stand-in check.
      let desktopPicture = UISuites.desktopPictureLayer(in: w)
      if desktopPicture != nil {
        app.showsStandInDesktop = false
        try await self.windowAtRest(ctx, "the stand-in desktop taken away", in: w)
      }
      let glass = try strips("glass")

      app.forcesSolidFrame = true
      try await self.windowAtRest(ctx, "the solid frame settled", in: w)
      ctx.expect(!app.palette.glassFrame, "the solid frame")
      let solid = try strips("solid")
      let frameColor = app.palette.background.srgbRGBA(for: w.effectiveAppearance)
      let expected = E2ECapture.Pixel(r: Int(frameColor.r * 255), g: Int(frameColor.g * 255), b: Int(frameColor.b * 255))

      for ((label, on), (_, off)) in zip(glass, solid) {
        // `dominant` is quantised to steps of 8: a flat color is within 4 of it, never closer than that by design.
        let onVaries = on.fractionDiffering(fromDominant: 6), offVaries = off.fractionDiffering(fromDominant: 6)
        let changed = on.fractionDiffering(from: off, by: 6)
        ctx.log("\(label): glass \(on.dominant) (\(String(format: "%.0f", onVaries * 100))% off it), solid \(off.dominant), expected \(expected); \(String(format: "%.0f", changed * 100))% changed")
        // The stand-in desktop's vertical stripes show through the glass, blurred, across the bottom margin.
        if label == "bottom margin", desktopPicture == nil {
          ctx.expect(onVaries > 0.2, "\(label): on glass, the stripes behind the window show through", String(format: "%.1f%% off the dominant color", onVaries * 100))
        }
        // F: checked against the desktop picture under the strip (`expectDesktopPictureFrame`): a picture of about the frame's
        // color there would leave the glass frame looking solid, rightly.
        if desktopPicture == nil {
          ctx.expect(changed > 0.5, "\(label): the glass frame isn't the solid frame", String(format: "%.1f%% of pixels changed", changed * 100))
        }
        ctx.expect(offVaries < 0.02, "\(label): solid, the frame is one flat color", String(format: "%.1f%% off", offVaries * 100))
        // The inactive-window dim (a background-mode run) darkens the whole window a little; under the card, the
        // levitation shadow is still about 2 % there (up to 6 levels).
        let shadow = label == "bottom margin" ? 6 : 0
        ctx.expect(off.dominant.close(to: expected, tolerance: (app.isKeyWindow ? 10 : 32) + shadow), "\(label): solid, the frame is the frame color",
                   "frame \(off.dominant), palette \(expected)")
      }
      if let desktopPicture {
        try UISuites.expectDesktopPictureFrame(ctx, w, desktopPicture, strips: stripRects(), glass: glass, solid: solid)
        return
      }
      // The stand-in is blue on the left and warm on the right: the glass follows it, the solid frame doesn't.
      let left = glass[2].1.dominant, right = glass[1].1.dominant
      ctx.expect(!left.close(to: right, tolerance: 16), "on glass, the left and right margins show different parts of what's behind",
                 "left \(left), right \(right)")
    }

    // The fill, measured: two page colors of the same appearance (Magic) change the glass margin by fill × the change
    // of the frame color, and the solid frame by all of it (both dimmed alike in an inactive window); the stand-in
    // behind is the same, so it cancels out. The colors go in as the shown page's own (its live state), so the app's
    // palette updates keep them. Magic rounds page colors to very dark or light ones, and under a dark system shows a
    // light page as the (dark) static background, so the light pair runs with the palette told the system is light.
    s.test("liquid glass: the frame color fills 85 % of the glass in a dark window, 65 % in a light one (measured)",
           requires: [.shellDriver, .captures, .fixtures]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      if !LiquidGlass.isAvailable { try ctx.skip("Liquid Glass needs macOS 26") }
      if MaxGlass.drawsFlat { try ctx.skip("our flat color shows here (Reduce Transparency, or a macOS ours can't draw on): no glass to see through") }
      if MaxGlass.increasesContrast { try ctx.skip("Increase Contrast veils the glass (B's look): the Increase Contrast test checks it") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let (previousScheme, systemIsDark) = (app.preferences.colorScheme, app.palette.systemIsDark)
      app.showsStandInDesktop = true
      app.colorScheme = .magic
      defer {
        app.forcesSolidFrame = false
        app.palette.systemIsDark = systemIsDark
        app.colorScheme = previousScheme
        app.showsStandInDesktop = false
      }
      let t = try await ctx.workspace(d, "Fill", tree: [("page", [])])
      try await ctx.clickRow(d, w, t["page"])
      let browser = try await ctx.readyBrowser(d, w, t["page"], fixtureReady: false)
      let tab = try ctx.unwrap(UUID(uuidString: t["page"]).flatMap { app.library.tab(withID: $0) }, "page")
      // The page's own colors arrive after it shows (its top is measured once it has settled): wait for them, so they
      // don't replace the colors set below.
      try await ctx.waitUntil("the page's own top measured", timeout: 8) { browser.state.topEdgeSampled }
      try await self.windowAtRest(ctx, "the page's own colors settled", in: w)

      /// The bottom margin's mean color (0–255) with `color` as the page's color.
      @MainActor func margin(_ color: String, solid: Bool, dark: Bool) async throws -> [Double] {
        app.forcesSolidFrame = solid
        let rgba = RGBA(hex: color)
        tab.liveState.pageTopColor = rgba
        tab.liveState.themeColor = rgba
        tab.liveState.pageBackgroundColor = rgba
        let name = "\(color) \(solid ? "solid" : "glass")"
        try await ctx.waitUntil("\(name): the palette has the page color", timeout: 3) { app.palette.appliedPage?.sampledTop == rgba }
        try await self.windowAtRest(ctx, "\(name): the frame settled", in: w)
        ctx.expect(app.palette.glassFrame == !solid, "\(name): the frame is \(solid ? "solid" : "glass")")
        ctx.expect(w.effectiveAppearance.isDark == dark, "\(name): the window is \(dark ? "dark" : "light")")
        let image = try ctx.unwrap(ctx.capture(w, "liquid-glass-fill-\(color)-\(solid ? "solid" : "glass")"), "\(name): window capture")
        ctx.expect(app.palette.appliedPage?.sampledTop == rgba, "\(name): the palette has this page color when captured")
        let width = w.frame.width, scale = CGFloat(image.width) / width
        let region = try ctx.unwrap(E2ERegion(image, NSRect(x: width * 0.4, y: 2, width: width * 0.55, height: 4), windowHeight: w.frame.height,
                                              scale: scale), "\(name): bottom margin")
        return region.meanRGB
      }

      for (label, colors, dark, fill) in [("dark", ("1F3B6E", "6E1F2E"), true, 0.85), ("light", ("5A8FB8", "C46A6A"), false, 0.65)] {
        app.palette.systemIsDark = dark ? systemIsDark : false
        let glassA = try await margin(colors.0, solid: false, dark: dark), glassB = try await margin(colors.1, solid: false, dark: dark)
        let solidA = try await margin(colors.0, solid: true, dark: dark), solidB = try await margin(colors.1, solid: true, dark: dark)
        let glassChange = zip(glassA, glassB).map { $0 - $1 }, solidChange = zip(solidA, solidB).map { $0 - $1 }
        // Least squares over the three channels: glass change ≈ fill × solid change.
        let measured = zip(glassChange, solidChange).map { $0 * $1 }.reduce(0, +) / solidChange.map { $0 * $0 }.reduce(0, +)
        ctx.log("\(label): glass change \(glassChange.map { Int($0.rounded()) }), solid change \(solidChange.map { Int($0.rounded()) }), fill \(String(format: "%.2f", measured))")
        ctx.expect(abs(measured - fill) <= 0.08, "\(label) window: the frame color fills \(Int(fill * 100)) % of the glass",
                   String(format: "measured %.2f", measured))
      }
    }

    s.test("liquid glass: focus mode's frame is glass on the solid frame too (Magic, accent-tinted)",
           requires: [.shellDriver, .captures]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      if !LiquidGlass.isAvailable { try ctx.skip("Liquid Glass needs macOS 26") }
      if MaxGlass.drawsFlat { try ctx.skip("our flat color shows here (Reduce Transparency, or a macOS ours can't draw on): no glass to see through") }
      if MaxGlass.increasesContrast { try ctx.skip("Increase Contrast veils the glass (B's look): the Increase Contrast test checks it") }
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let previousScheme = app.preferences.colorScheme
      app.showsStandInDesktop = true
      app.preferences.colorScheme = .magic
      app.forcesSolidFrame = true
      defer {
        app.focus.setFocusMode(false)
        app.preferences.colorScheme = previousScheme
        app.forcesSolidFrame = false
        app.showsStandInDesktop = false
      }
      app.focus.setFocusMode(true)
      try await ctx.waitUntil("focus mode with the sidebar and the top bar hidden", timeout: 4) {
        app.focus.focusMode && !app.layout.showLeftPanel && !app.layout.currentShowTopBar
      }
      try await self.windowAtRest(ctx, "the solid frame fades out (slowSmooth)", in: w)
      ctx.expect(!app.palette.glassFrame, "the solid frame: not glass outside focus mode")
      let image = try ctx.unwrap(ctx.capture(w, "liquid-glass-focus"), "window capture")
      let width = w.frame.width, scale = CGFloat(image.width) / width
      let margin = try ctx.unwrap(E2ERegion(image, NSRect(x: width * 0.2, y: 2, width: width * 0.6, height: 4), windowHeight: w.frame.height,
                                            scale: scale), "bottom margin")
      let varies = margin.fractionDiffering(fromDominant: 6)
      ctx.log("focus mode, solid frame: bottom margin \(margin.dominant), \(String(format: "%.0f", varies * 100))% off it")
      ctx.expect(varies > 0.2, "the stripes behind the window show through focus mode's frame", String(format: "%.1f%% off the dominant color", varies * 100))
    }

    s.test("liquid glass: a mini-window's background is glass, light or dark",
           requires: [.shellDriver, .captures, .fixtures]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      if !LiquidGlass.isAvailable { try ctx.skip("Liquid Glass needs macOS 26") }
      if MaxGlass.drawsFlat { try ctx.skip("our flat color shows here (Reduce Transparency, or a macOS ours can't draw on): no glass to see through") }
      if MaxGlass.increasesContrast { try ctx.skip("Increase Contrast veils the glass (B's look): the Increase Contrast test checks it") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let previousScheme = app.preferences.colorScheme
      app.showsStandInDesktop = true
      defer {
        app.colorScheme = previousScheme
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

      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        let frame = scheme.title
        try await self.waitAppearance(ctx, in: mini, dark: scheme == .dark)
        ctx.expect(mini.effectiveAppearance.isDark == (scheme == .dark), "\(frame): the mini-window is \(scheme == .dark ? "dark" : "light")")
        let image = try ctx.unwrap(ctx.capture(mini, "liquid-glass-mini-\(scheme.rawValue)"), "mini-window capture")
        let width = mini.frame.width, scale = CGFloat(image.width) / width
        // The 8 pt margin under the page card, across the stand-in's stripes.
        let margin = try ctx.unwrap(E2ERegion(image, NSRect(x: 20, y: 2, width: width - 40, height: 4), windowHeight: mini.frame.height,
                                              scale: scale), "bottom margin")
        let varies = margin.fractionDiffering(fromDominant: 6)
        ctx.log("\(frame): mini-window bottom margin \(margin.dominant), \(String(format: "%.0f", varies * 100))% off it")
        ctx.expect(varies > 0.2, "\(frame): the stripes behind the mini-window show through its background",
                   String(format: "%.1f%% off the dominant color", varies * 100))
      }
    }

    // A mini-window over a video playing in the browser window lies on the desktop picture (`MiniWindowVideoGlass`): the
    // window opaque, its glass clear, no backdrop left live for WindowServer to redo at every video frame. The video plays
    // first, then the app's first mini-window opens over it (one already playing counts). Captured light and dark on the
    // picture (its corners rounded, its shadow on); a question over its page keeps it live (the card's own glass), and
    // so does the video pausing, or taken out of the page (a muted one, with nothing else to say it stopped).
    // In front: it raises the video's window over the mini-window and reads what the window server shows, which a
    // background run's windows, off the desktop in use, never are.
    s.test("liquid glass: a mini-window over a playing video lies on the desktop picture with no live backdrop, live again once it pauses",
           requires: [.shellDriver, .fixtures, .realEngine, .captures, .foreground]) { ctx in
      if !LiquidGlass.isAvailable { try ctx.skip("Liquid Glass needs macOS 26") }
      if MaxGlass.drawsFlat { try ctx.skip("our flat color shows here: no live glass to spare") }
      if MaxGlassBackdrop.shared.backdrop != .wallpaper { try ctx.skip("the desktop-picture backdrop only") }
      if ProcessInfo.processInfo.environment[MiniWindowVideoGlass.optOutVariable] == "1" {
        try ctx.skip("\(MiniWindowVideoGlass.optOutVariable)=1: live glass kept (the A/B)")
      }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let previousScheme = app.preferences.colorScheme
      defer { app.colorScheme = previousScheme }
      let t = try await ctx.workspace(d, "Mini video glass", tree: [("video", []), ("mini", [])],
                                      urls: [try ctx.fixture("/media/video.html", ["src": "webm"]), try ctx.fixture("/dialogs/index.html")])
      let mini = t["mini"], video = t["video"]
      let miniID = try ctx.unwrap(UUID(uuidString: mini), "page id")
      let videoTab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: video), "video id")), "video page")

      // The video first.
      try await ctx.clickRow(d, w, video)
      let player = try await ctx.readyBrowser(d, w, video)
      try await ctx.waitUntil("the video plays", timeout: 10) { videoTab.liveState.isPlayingVideo }

      // Then the first mini-window, over it.
      await d.e2eOpenMiniWindow(tabID: mini)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: mini) != nil }
      let window = try ctx.unwrap(d.e2eMiniWindow(tabID: mini), "mini-window")
      ctx.env.registerOwnWindow(window)
      ctx.onCleanup { if d.e2eMiniWindow(tabID: mini) != nil { app.effects.miniWindows.close(tabID: miniID) } }
      window.setFrameOrigin(NSPoint(x: w.frame.midX - window.frame.width / 2, y: w.frame.midY - window.frame.height / 2))
      window.makeKeyAndOrderFront(nil)
      ctx.expect(window.frame.intersects(w.frame), "the mini-window lies over the browser window")
      ctx.expect(videoTab.liveState.isPlayingVideo, "the video still plays in the browser window")

      try await self.windowAtRest(ctx, "the mini-window settled over the video", in: window)
      ctx.log("the rule reads: \(MiniWindowVideoGlassWatch.shared.explain(window))")
      try await ctx.waitUntil("the mini-window lies on the desktop picture", timeout: 3) {
        MaxGlassWallpaperView.shown[window.windowNumber] != nil
      }
      let shown = try ctx.unwrap(MaxGlassWallpaperView.shown[window.windowNumber], "what the mini-window shows")
      ctx.log("mini-window \(window.windowNumber) backdrop=\(shown.shows) (\(shown.brief))")
      if shown.shows != "wallpaper" { try ctx.skip("this desktop can't be drawn (\(shown.shows)): the window stays live, rightly") }
      try await ctx.waitUntil("its glass clear on the picture", timeout: 2) { MaxGlassWindows.clearsOverDesktop(window) }
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        try await self.waitAppearance(ctx, in: window, dark: scheme == .dark)
        let live = MiniWindowVideoGlass.liveBackdrops(in: window)
        ctx.log("\(scheme.title) on the picture: opaque \(window.isOpaque), live backdrops \(live), shadow \(window.hasShadow)")
        ctx.expect(window.isOpaque, "\(scheme.title): opaque on the picture")
        ctx.expectEqual(live, 0, "\(scheme.title): no backdrop left live over the video")
        ctx.expect(window.hasShadow, "\(scheme.title): the window keeps its shadow on the picture")
        let image = try ctx.unwrap(ctx.capture(window, "mini-video-glass-picture-\(scheme.rawValue)"), "\(scheme.title): mini-window capture")
        let corner = UISuites.alpha(image, x: 0, y: 0), middle = UISuites.alpha(image, x: image.width / 2, y: 2)
        ctx.log("\(scheme.title): corner alpha \(corner), top edge alpha \(middle)")
        ctx.expect(corner < 255 && middle == 255, "\(scheme.title): the window's corners stay rounded on the picture")
      }

      // The browser window raised over it without a key change (`orderFront` alone): its video in front, live glass;
      // the mini-window raised again, the picture.
      let key = NSApp.keyWindow
      w.orderFront(nil)
      ctx.expect(NSApp.keyWindow === key, "raised without a key change")
      try await ctx.waitUntil("live glass with the video window in front of it", timeout: 3) { !window.isOpaque }
      window.orderFront(nil)
      try await ctx.waitUntil("on the picture again in front", timeout: 3) {
        window.isOpaque && MaxGlassWindows.clearsOverDesktop(window) && MiniWindowVideoGlass.liveBackdrops(in: window) == 0
      }

      // A question over its page: the card's own glass is live, so the window is too; answered, the picture again.
      let page = try ctx.unwrap(d.e2eBrowser(tabID: mini), "mini-window page")
      try await ctx.waitForJS(page, "window.__ready === true", timeout: 15)
      let questions = PageCards.presenter(for: miniID)
      _ = try await ctx.js(page, "(setTimeout(function () { document.getElementById('alert').click(); }, 0), true)")
      try await ctx.waitUntil("the alert shows in the mini-window", timeout: 5) {
        if case .jsDialog? = questions.current { return true } else { return false }
      }
      try await ctx.waitUntil("live glass while the question shows", timeout: 3) { !window.isOpaque }
      let liveWithQuestion = MiniWindowVideoGlass.liveBackdrops(in: window)
      ctx.log("a question over the page: opaque \(window.isOpaque), live backdrops \(liveWithQuestion)")
      ctx.expect(liveWithQuestion > 0, "the window's and the card's glass are live")
      questions.dismiss()
      try await ctx.waitUntil("on the picture again once it's answered", timeout: 3) {
        window.isOpaque && MaxGlassWindows.clearsOverDesktop(window) && MiniWindowVideoGlass.liveBackdrops(in: window) == 0
      }

      // Paused: live glass again, see-through, after the hold.
      _ = try await ctx.js(player, "(document.getElementById('main').pause(), true)")
      try await ctx.waitUntil("live glass again once the video pauses", timeout: 3) {
        !window.isOpaque && MaxGlassWallpaperView.shown[window.windowNumber] == nil
      }
      ctx.expect(window.backgroundColor == .clear, "see-through again")
      let live = MiniWindowVideoGlass.liveBackdrops(in: window)
      ctx.log("paused: live backdrops \(live)")
      ctx.expect(live > 0, "its glass is live again")
      _ = try ctx.unwrap(ctx.capture(window, "mini-video-glass-live-after-pause"), "mini-window capture after the pause")

      // Playing again: back on the picture. Then the muted video taken out of the page: it stops counting, live again.
      _ = try await ctx.js(player, "(document.getElementById('main').play(), true)")
      try await ctx.waitUntil("on the picture again as it plays", timeout: 5) {
        window.isOpaque && MaxGlassWindows.clearsOverDesktop(window)
      }
      _ = try await ctx.js(player, "(document.getElementById('main').remove(), true)")
      try await ctx.waitUntil("a playing video taken out of the page no longer plays", timeout: 3) { !videoTab.liveState.isPlayingVideo }
      try await ctx.waitUntil("live glass again once it's gone", timeout: 3) { !window.isOpaque }

      // A video playing inside the mini-window itself also puts it on the desktop picture (no 30 fps live-glass blur).
      let selfVideo = try await ctx.workspace(d, "Mini own video glass", tree: [("own", [])],
                                              urls: [try ctx.fixture("/media/video.html", ["src": "webm"])])
      let own = selfVideo["own"]
      let ownID = try ctx.unwrap(UUID(uuidString: own), "own video id")
      let ownTab = try ctx.unwrap(app.library.tab(withID: ownID), "own video tab")
      try await ctx.clickRow(d, w, own)
      let ownPlayer = try await ctx.readyBrowser(d, w, own)
      try await ctx.waitUntil("own video plays", timeout: 10) { ownTab.liveState.isPlayingVideo }
      await d.e2eOpenMiniWindow(tabID: own)
      try await ctx.waitUntil("own mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: own) != nil }
      let ownWindow = try ctx.unwrap(d.e2eMiniWindow(tabID: own), "own mini-window")
      ctx.env.registerOwnWindow(ownWindow)
      ctx.onCleanup { if d.e2eMiniWindow(tabID: own) != nil { app.effects.miniWindows.close(tabID: ownID) } }
      ownWindow.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("own-video mini-window lies on the desktop picture with no live backdrop", timeout: 5) {
        ownWindow.isOpaque && MaxGlassWindows.clearsOverDesktop(ownWindow) && MiniWindowVideoGlass.liveBackdrops(in: ownWindow) == 0
      }
      _ = try await ctx.js(ownPlayer, "(document.getElementById('main').pause(), true)")
      try await ctx.waitUntil("own-video mini-window returns to live glass once paused", timeout: 3) {
        !ownWindow.isOpaque && MiniWindowVideoGlass.liveBackdrops(in: ownWindow) > 0
      }
    }

    // Dew's glass is ours alone. No layer in the window runs Apple's glass filter (`glassBackground`, what
    // SwiftUI's `glassEffect` and AppKit's glass views put on their backdrop), and the frame draws ours: the desktop
    // picture or our live backdrop, or, where ours can't draw, our flat color (the next test).
    s.test("liquid glass: every glass in Dew's window is ours, never Apple's", requires: [.shellDriver]) { ctx in
      if !LiquidGlass.isAvailable { try ctx.skip("Liquid Glass needs macOS 26") }
      let (_, w) = try await ctx.shell()
      try await self.windowAtRest(ctx, in: w)
      _ = await ctx.poll(timeout: 0.8) { MaxGlassWallpaperView.shown[w.windowNumber] != nil }
      ctx.log("arm: \(MaxGlass.arm)")
      ctx.expect(MaxGlass.mode == .own, "the arm is our glass", MaxGlass.arm)
      let apple = UISuites.appleGlassLayers(in: w)
      ctx.expect(apple.isEmpty, "no layer in the window runs Apple's glass, and no system material is in its content", apple.prefix(3).joined(separator: "; "))
      let shown = try ctx.unwrap(MaxGlassWallpaperView.shown[w.windowNumber], "what the window's frame shows")
      ctx.log("window \(w.windowNumber) backdrop=\(shown.shows) (\(shown.why))")
      let ours = MaxGlass.drawsFlat ? ["solid"] : ["wallpaper", "live"]
      ctx.expect(ours.contains(shown.shows), "the frame shows our glass (\(ours.joined(separator: " or ")))", shown.shows)
    }

    // Increase Contrast on our glass: the frame's glass is Dew's fill over the veil (the flat gray at 70 %) over the
    // desktop picture, measured against that model and against the plain one (no veil), and never Apple's glass. Runs
    // only with Increase Contrast on: the real setting on a test Mac, or the lab's `DEW_GLASS_TEST=increasecontrast`.
    s.test("liquid glass: with Increase Contrast our glass is veiled, never Apple's",
           requires: [.shellDriver, .captures]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      if !LiquidGlass.isAvailable { try ctx.skip("Liquid Glass needs macOS 26") }
      if !MaxGlass.increasesContrast { try ctx.skip("Increase Contrast is off on this Mac") }
      if MaxGlass.drawsFlat { try ctx.skip("our flat color shows here: no glass to veil (the flat test covers it)") }
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let previousScheme = app.preferences.colorScheme
      defer { app.forcesSolidFrame = false; app.colorScheme = previousScheme }
      ctx.log("arm: \(MaxGlass.arm); Increase Contrast \(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? "on (the Mac's setting)" : "on (lab switch)")")
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.forcesSolidFrame = false
        app.colorScheme = scheme
        try await self.waitAppearance(ctx, in: w, dark: scheme == .dark)
        let name = "\(scheme.title), Increase Contrast"
        let apple = UISuites.appleGlassLayers(in: w)
        ctx.expect(apple.isEmpty, "\(name): no layer runs Apple's glass, no system material", apple.prefix(3).joined(separator: "; "))
        _ = ctx.capture(w, "liquid-glass-increase-contrast-\(scheme.rawValue)")
        guard let desktop = UISuites.desktopPictureLayer(in: w) else {
          ctx.log("\(name): this window shows live glass, not the desktop picture: the veil's share isn't measured here")
          continue
        }
        let width = w.frame.width, height = w.frame.height
        let strips: [(String, NSRect)] = [("bottom margin", NSRect(x: width * 0.4, y: 1, width: width * 0.55, height: 2)),
                                          ("right margin", NSRect(x: width - 3, y: height * 0.6, width: 2, height: height * 0.3)),
                                          ("left margin", NSRect(x: 2, y: height * 0.3, width: 4, height: height * 0.4))]
        @MainActor func regions(_ tag: String) throws -> [[Double]] {
          let image = try ctx.unwrap(ctx.capture(w, "liquid-glass-ic-\(tag)-\(scheme.rawValue)"), "\(name): \(tag) capture")
          let scale = CGFloat(image.width) / width
          return try strips.map { label, rect in
            try ctx.unwrap(E2ERegion(image, rect, windowHeight: height, scale: scale), "\(name): \(label)").meanRGB
          }
        }
        let glass = try regions("glass")
        app.forcesSolidFrame = true
        try await self.windowAtRest(ctx, "\(name): the solid frame settled", in: w)
        let solid = try regions("solid")
        app.forcesSolidFrame = false
        let image = try ctx.unwrap(desktop.layer.contents.map { $0 as! CGImage }, "\(name): the desktop picture")
        let origin = desktop.view.convert(desktop.view.bounds, to: nil).origin, frame = desktop.layer.frame
        let scale = CGFloat(image.width) / max(frame.width, 1)
        let picture = try strips.map { label, rect in
          try ctx.unwrap(E2ERegion(image, rect.offsetBy(dx: -origin.x - frame.minX, dy: -origin.y - frame.minY),
                                   windowHeight: frame.height, scale: scale), "\(name): \(label) of the picture").meanRGB
        }
        // Two models of each strip: Dew's fill over the veil over the picture (Increase Contrast), and Dew's fill over the
        // picture alone (no veil). The glass must match the veiled one, and clearly better than the plain one.
        let dark = w.effectiveAppearance.isDark
        let fill = app.palette.frameGlassFillOpacity(dark: dark)
        let veilColor = MaxGlass.contrastVeil(dark: dark)
        let veil = NSColor(cgColor: veilColor.copy(alpha: 1) ?? veilColor)?.usingColorSpace(.sRGB)
        let veilRGB = [veil?.redComponent, veil?.greenComponent, veil?.blueComponent].map { Double($0 ?? 0) * 255 }
        let alpha = Double(veilColor.alpha)
        var errVeiled = 0.0, errPlain = 0.0, spread = 0.0, n = 0.0
        for i in strips.indices {
          for c in 0..<3 {
            let under = alpha * veilRGB[c] + (1 - alpha) * picture[i][c]
            let veiled = fill * solid[i][c] + (1 - fill) * under
            let plain = fill * solid[i][c] + (1 - fill) * picture[i][c]
            errVeiled += abs(glass[i][c] - veiled); errPlain += abs(glass[i][c] - plain); spread += abs(veiled - plain); n += 1
          }
        }
        errVeiled /= n; errPlain /= n; spread /= n
        ctx.log(String(format: "%@: fill %.2f, veil %.0f/%.0f/%.0f at %.2f; glass off the veiled model by %.1f levels, off the plain one by %.1f (the two models %.1f apart)",
                       name, fill, veilRGB[0], veilRGB[1], veilRGB[2], alpha, errVeiled, errPlain, spread))
        guard spread >= 3 else { ctx.log("\(name): the picture is about the veil's color here: the two looks can't be told apart"); continue }
        ctx.expect(errVeiled < errPlain * 0.5 && errVeiled <= 6, "\(name): the frame's glass is veiled (Dew's fill over the veil over the picture)",
                   String(format: "off the veiled model %.1f, the plain %.1f", errVeiled, errPlain))
      }
    }

    // Mission Control's blur over the pages (`MissionControlBlurLayer`): a glass surface of its own, over
    // the page card. It must be ours (no Apple's glass filter, no system material), and it must blur: a busy page under
    // it loses most of its fine contrast, so it never lies clear over the content. Over our flat color it's the gray.
    s.test("liquid glass: Mission Control's blur over the page is our glass, and blurs the page (never Apple's, never clear)",
           requires: [.shellDriver, .captures, .fixtures]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      if !LiquidGlass.isAvailable { try ctx.skip("the blur is glass from macOS 26") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      defer { app.missionControlBlur = false }
      let article = try ctx.fixture("/text/article.html")   // a busy page: fine text across the card
      let t = try await ctx.workspace(d, "Blur", tree: [("article", [])], urls: [article])
      await d.e2eSelectWorkspace(id: t.ws)
      let page = try await ctx.readyBrowser(d, w, t["article"], fixtureReady: false)
      if !ctx.runner.engineIsMock { try await ctx.waitForJS(page, "performance.getEntriesByName('first-contentful-paint').length > 0", timeout: 5) }
      try await self.windowAtRest(ctx, "the article painted", in: w)
      // The busiest band of the page card (the sidebar is on the left), in window points from the bottom: the article's
      // text sits at its top on a tall window and fills more of a short one, so the band is picked with the blur off.
      let width = w.frame.width, height = w.frame.height
      let bands = (0..<8).map { i in NSRect(x: width * 0.22, y: height * (0.06 + 0.11 * Double(i)), width: width * 0.7, height: height * 0.11) }
      var rect = bands[0]
      @MainActor func detail(_ name: String) throws -> Double {
        // Composited as the window is now: a window in the background can be handed back as an older frame.
        E2ESettledCapture.recomposite(w)
        let image = try ctx.unwrap(ctx.capture(w, "mission-control-blur-\(name)"), "\(name): window capture")
        return try ctx.unwrap(UISuites.fineContrast(image, rect, windowHeight: height, scale: CGFloat(image.width) / width),
                              "\(name): the page region")
      }
      app.missionControlBlur = false
      try await self.windowAtRest(ctx, "the blur off", in: w)
      let first = try ctx.unwrap(ctx.capture(w, "mission-control-blur-pick"), "window capture to pick the band")
      let scores = bands.map { UISuites.fineContrast(first, $0, windowHeight: height, scale: CGFloat(first.width) / width) ?? 0 }
      rect = bands[scores.indices.max { scores[$0] < scores[$1] } ?? 0]
      ctx.log("the busiest band: \(rect) (\(scores.map { String(format: "%.2f", $0) }.joined(separator: " ")))")
      let off = try detail("off")
      app.missionControlBlur = true
      try await self.windowAtRest(ctx, "the blur on", in: w)
      // The window's capture can trail its layers by a few frames after the glass's fade-in ends (its layers at rest,
      // the capture still nearly the page): read it until two captures in a row agree.
      var on = try detail("on")
      for _ in 0..<20 {
        await ctx.sleep(0.1)
        let previous = on
        on = try detail("on")
        if abs(on - previous) < 0.1 { break }
      }
      let apple = UISuites.appleGlassLayers(in: w)
      ctx.expect(apple.isEmpty, "the blur's glass is ours: no Apple's glass filter, no system material", apple.prefix(3).joined(separator: "; "))
      if !MaxGlass.drawsFlat {
        let ours = UISuites.ourGlassBackdrops(in: w)
        ctx.expect(ours > 0, "the blur draws our backdrop (DewMaxGlass)", "\(ours) of our backdrop layers in the window")
      }
      ctx.log(String(format: "fine contrast over the page: %.2f without the blur, %.2f with it (%@)", off, on,
                     MaxGlass.drawsFlat ? "flat color" : "our glass"))
      ctx.expect(off > 2, "the page under it is busy (a fair test)", String(format: "%.2f", off))
      ctx.expect(on < off * 0.6, "with the blur on, the page's fine detail is mostly gone: not clear over the content",
                 String(format: "%.2f → %.2f", off, on))
      app.missionControlBlur = false
      try await self.windowAtRest(ctx, "the blur off again", in: w)
      let back = try detail("back")
      ctx.expect(back > off * 0.8, "with the blur off again, the page is sharp again", String(format: "%.2f → %.2f", off, back))
    }

    // Where our glass can't draw (Reduce Transparency; a macOS without the private classes ours needs) every glass is our
    // flat color, never Apple's glass and never an empty window: the frame's fill over gray 0.17 (dark) or 0.93 (light),
    // in an opaque window. The lab proves the unsupported case with `DEW_GLASS_TEST=unsupported` (the product reads no
    // switch) and Reduce Transparency with `DEW_GLASS_TEST=reducetransparency` (the shared test Mac's setting is left
    // alone); a Mac with Reduce Transparency on runs it in the product.
    s.test("liquid glass: where ours can't draw, the frame is our flat color, never Apple's glass",
           requires: [.shellDriver, .captures]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      if !LiquidGlass.isAvailable { try ctx.skip("Liquid Glass needs macOS 26") }
      if !MaxGlass.drawsFlat {
        try ctx.skip("our glass draws on this Mac: the flat color shows only with Reduce Transparency or an unsupported macOS (the lab: DEW_GLASS_TEST=unsupported)")
      }
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let previousScheme = app.preferences.colorScheme
      defer { app.colorScheme = previousScheme }
      let reason = MaxGlass.reducesTransparency ? "Reduce Transparency" : "unsupported"
      ctx.log("arm: \(MaxGlass.arm); flat because: \(reason)")
      ctx.expect(MaxGlass.mode == .own, "the arm stays ours (never Apple's) where ours can't draw", MaxGlass.arm)
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        try await self.waitAppearance(ctx, in: w, dark: scheme == .dark)
        let dark = w.effectiveAppearance.isDark
        let name = "\(scheme.title) (\(reason))"
        let shown = try ctx.unwrap(MaxGlassWallpaperView.shown[w.windowNumber], "\(name): what the frame shows")
        ctx.log("\(name): window \(w.windowNumber) backdrop=\(shown.shows) (\(shown.why))")
        ctx.expect(shown.shows == "solid" && shown.why == reason, "\(name): the frame shows our flat color", "\(shown.shows) (\(shown.why))")
        ctx.expect(w.isOpaque, "\(name): the window is opaque (never an empty, see-through window)")
        let apple = UISuites.appleGlassLayers(in: w)
        ctx.expect(apple.isEmpty, "\(name): no layer in the window runs Apple's glass", apple.prefix(3).joined(separator: "; "))
        ctx.expect(app.palette.glassFrame, "\(name): the frame is our glass (flat), not the solid frame")
        let slug = reason == "unsupported" ? "unsupported" : "reduce-transparency"
        let image = try ctx.unwrap(ctx.capture(w, "liquid-glass-flat-\(slug)-\(scheme.rawValue)"), "\(name): window capture")
        let width = w.frame.width, scale = CGFloat(image.width) / width
        let margin = try ctx.unwrap(E2ERegion(image, NSRect(x: width * 0.4, y: 1, width: width * 0.55, height: 2), windowHeight: w.frame.height,
                                              scale: scale), "\(name): bottom margin")
        // The frame's fill over the flat gray: fill × frame color + (1 − fill) × gray, in sRGB.
        let frame = app.palette.background.srgbRGBA(for: w.effectiveAppearance)
        let gray = NSColor(cgColor: MaxGlass.flatColor(dark: dark))?.usingColorSpace(.sRGB)
        let g = Double(gray?.redComponent ?? (dark ? 0.17 : 0.93))
        let fill = app.palette.frameGlassFillOpacity(dark: dark)
        func mix(_ c: Double) -> Int { Int(((fill * c + (1 - fill) * g) * 255).rounded()) }
        let expected = E2ECapture.Pixel(r: mix(Double(frame.r)), g: mix(Double(frame.g)), b: mix(Double(frame.b)))
        let varies = margin.fractionDiffering(fromDominant: 6)
        ctx.log("\(name): bottom margin \(margin.dominant) (\(String(format: "%.1f", varies * 100))% off it), expected \(expected) (fill \(fill) over gray \(String(format: "%.3f", g)))")
        ctx.expect(varies < 0.02, "\(name): the frame is one flat color", String(format: "%.1f%% off", varies * 100))
        // An inactive window (a background-mode run) is dimmed a little; the card's levitation shadow is ~2 % there.
        ctx.expect(margin.dominant.close(to: expected, tolerance: (app.isKeyWindow ? 10 : 32) + 6),
                   "\(name): the frame is its fill over our flat gray", "frame \(margin.dominant), expected \(expected)")
      }
    }
  }
}

extension UISuites {
  /// Every layer in `window` that runs Apple's glass filter (`glassBackground`: SwiftUI's `glassEffect`, AppKit's glass
  /// views), and every system material view (`NSVisualEffectView`, the fallback our materials replaced) in Dew's own
  /// content, as "class: filters" lines; empty when all its glass is ours. AppKit's titlebar, outside the
  /// content view, is the system's and isn't counted.
  @MainActor static func appleGlassLayers(in window: NSWindow) -> [String] {
    guard let root = (window.contentView?.superview ?? window.contentView)?.layer else { return [] }
    var found: [String] = []
    func walkViews(_ view: NSView) {
      if view is NSVisualEffectView { found.append("\(type(of: view)): a system material in Dew's content") }
      for sub in view.subviews { walkViews(sub) }
    }
    if let content = window.contentView { walkViews(content) }
    func walk(_ layer: CALayer) {
      let filters = (layer.filters ?? []).map { String(describing: $0) }
      if filters.contains(where: { $0.contains("glassBackground") }) {
        found.append("\(type(of: layer)): \(filters.joined(separator: ", "))")
      }
      for sub in layer.sublayers ?? [] { walk(sub) }
      if let mask = layer.mask { walk(mask) }
    }
    walk(root)
    return found
  }

  /// The desktop picture laid under `window` by max glass's wallpaper glass (F), when the window shows it now
  /// (`MaxGlassWallpaperView.shown`: `backdrop=wallpaper`, the same words as its proof line); nil for Apple's glass, live
  /// glass (asked for, or F's fallback) and the plain frame.
  @MainActor static func desktopPictureLayer(in window: NSWindow) -> (view: MaxGlassWallpaperView, layer: CALayer)? {
    guard MaxGlass.mode == .own, MaxGlassBackdrop.shared.backdrop == .wallpaper,
          MaxGlassWallpaperView.shown[window.windowNumber]?.shows == "wallpaper",
          let root = window.contentView?.superview ?? window.contentView else { return nil }
    func find(_ view: NSView) -> MaxGlassWallpaperView? {
      if let found = view as? MaxGlassWallpaperView { return found }
      for sub in view.subviews { if let found = find(sub) { return found } }
      return nil
    }
    // Its one sublayer is the picture, fixed to the screen (`MaxGlassWallpaperView.place`).
    guard let view = find(root), let layer = view.layer?.sublayers?.first else { return nil }
    return (view, layer)
  }

  /// F's promise for the frame: it shows the glazed desktop picture laid under it, not what's behind the window. Checked
  /// in-process, with no capture of the screen: the window's own proof line says `backdrop=wallpaper` (and the proof file
  /// has it when the run keeps one), the window is opaque, and each frame strip of the window capture moves away from the
  /// solid frame color towards the laid picture's color under that strip (glass − solid ≈ k × (picture − solid), k the
  /// share of the picture the theme's fill lets through). With the left and right margins over different colors of the
  /// picture, the glass shows them different too.
  @MainActor static func expectDesktopPictureFrame(_ ctx: E2EContext, _ w: NSWindow, _ desktop: (view: MaxGlassWallpaperView, layer: CALayer),
                                                  strips: [(String, NSRect)], glass: [(String, E2ERegion)], solid: [(String, E2ERegion)]) throws {
    let shown = try ctx.unwrap(MaxGlassWallpaperView.shown[w.windowNumber], "F: what the window shows")
    ctx.log("F: window \(w.windowNumber) backdrop=\(shown.shows) (\(shown.brief))")
    ctx.expect(shown.shows == "wallpaper", "F: the frame shows the desktop picture (backdrop=wallpaper)", shown.shows)
    if let proof = MaxGlass.proofFile {
      let text = (try? String(contentsOfFile: proof, encoding: .utf8)) ?? ""
      ctx.expect(text.contains("window \(w.windowNumber) backdrop=wallpaper"), "F: the proof file has the window's backdrop=wallpaper line",
                 text.isEmpty ? "no proof file" : "\(text.split(separator: "\n").count) lines, none for window \(w.windowNumber)")
    }
    ctx.expect(w.isOpaque, "F: the window is opaque over its desktop picture (nothing behind it shows)")
    let image = try ctx.unwrap(desktop.layer.contents.map { $0 as! CGImage }, "F: the desktop picture is laid under the window")
    // The strips in the picture's own space: the layer is the screen, placed relative to the wallpaper view.
    let origin = desktop.view.convert(desktop.view.bounds, to: nil).origin, frame = desktop.layer.frame
    ctx.expect(abs(frame.width - (w.screen?.frame.width ?? 0)) < 1, "F: the picture is the screen's size, fixed to the screen", "\(frame)")
    let scale = CGFloat(image.width) / max(frame.width, 1)
    var picture: [[Double]] = []
    for (label, rect) in strips {
      let inPicture = rect.offsetBy(dx: -origin.x - frame.minX, dy: -origin.y - frame.minY)
      picture.append(try ctx.unwrap(E2ERegion(image, inPicture, windowHeight: frame.height, scale: scale), "F: \(label) of the picture").meanRGB)
    }
    // Least squares over every strip and channel: glass − solid ≈ k × (picture − solid).
    var gp = 0.0, pp = 0.0, gg = 0.0, n = 0.0
    for (i, (label, on)) in glass.enumerated() {
      let g = on.meanRGB, f = solid[i].1.meanRGB, p = picture[i]
      ctx.log(String(format: "F: %@: glass %.0f/%.0f/%.0f, solid %.0f/%.0f/%.0f, picture under it %.0f/%.0f/%.0f",
                     label, g[0], g[1], g[2], f[0], f[1], f[2], p[0], p[1], p[2]))
      for c in 0..<3 { let dg = g[c] - f[c], dp = p[c] - f[c]; gp += dg * dp; pp += dp * dp; gg += dg * dg; n += 1 }
    }
    let contrast = (pp / n).squareRoot()
    guard contrast >= 12 else {
      // The picture is the frame's color there: glass and solid look alike, rightly; nothing to tell them by.
      ctx.log(String(format: "F: the desktop picture is within %.0f levels of the frame color under the strips: not compared", contrast))
      return
    }
    let k = gp / pp, cosine = gp / max((gg * pp).squareRoot(), 1e-9)
    var residual = 0.0
    for (i, (_, on)) in glass.enumerated() {
      let g = on.meanRGB, f = solid[i].1.meanRGB, p = picture[i]
      for c in 0..<3 { let r = (g[c] - f[c]) - k * (p[c] - f[c]); residual += r * r }
    }
    residual = (residual / n).squareRoot()
    let fit = String(format: "k %.2f, cos %.2f, residual %.1f levels, picture %.0f levels off the frame color", k, cosine, residual, contrast)
    ctx.log("F: \(fit)")
    ctx.expect(cosine > 0.8 && k > 0.15 && k < 1.1, "F: the glass frame takes its color from the desktop picture laid under it", fit)
    // Different parts of the picture under the left and right margins: the glass shows them different too.
    let leftPicture = picture[2], rightPicture = picture[1]
    let apart = zip(leftPicture, rightPicture).map { abs($0 - $1) }.max() ?? 0
    if apart >= 24 {
      let left = glass[2].1.dominant, right = glass[1].1.dominant
      ctx.expect(!left.close(to: right, tolerance: 4), "F: on glass, the left and right margins show different parts of the desktop picture",
                 "left \(left), right \(right), picture \(Int(apart)) levels apart")
    } else {
      ctx.log("F: the desktop picture is \(Int(apart)) levels apart under the left and right margins: not compared")
    }
  }
}

extension UISuites {
  /// The alpha (0–255) of a capture's pixel, row 0 the top.
  static func alpha(_ image: CGImage, x: Int, y: Int) -> Int {
    var pixel = [UInt8](repeating: 0, count: 4)
    guard let ctx = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return -1 }
    ctx.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
    return Int(pixel[3])
  }
}

extension E2ERegion {
  /// Mean red, green and blue (0–255).
  var meanRGB: [Double] {
    var sums = [0.0, 0.0, 0.0]
    for i in 0..<count { for c in 0..<3 { sums[c] += Double(pixels[i * 4 + c]) } }
    return sums.map { $0 / Double(max(count, 1)) }
  }
}

extension UISuites {
  /// Mean absolute difference between horizontally neighboring pixels (luma, 0–255) in `rect` (window points, bottom-left
  /// origin) of a window capture: high over text, low over a blur or a flat color.
  @MainActor static func fineContrast(_ image: CGImage, _ rect: NSRect, windowHeight: CGFloat, scale: CGFloat) -> Double? {
    let crop = CGRect(x: rect.minX * scale, y: (windowHeight - rect.maxY) * scale, width: rect.width * scale, height: rect.height * scale).integral
    guard let part = image.cropping(to: crop), part.width > 2, part.height > 0 else { return nil }
    let w = part.width, h = part.height
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.draw(part, in: CGRect(x: 0, y: 0, width: w, height: h))
    var sum = 0.0, n = 0.0
    for y in 0..<h {
      var last = -1.0
      for x in 0..<w {
        let i = (y * w + x) * 4
        let luma = 0.2126 * Double(bytes[i]) + 0.7152 * Double(bytes[i + 1]) + 0.0722 * Double(bytes[i + 2])
        if last >= 0 { sum += abs(luma - last); n += 1 }
        last = luma
      }
    }
    return n > 0 ? sum / n : nil
  }

  /// Our backdrop layers in `window` (`MaxGlassRecipe.makeBackdrop` names their group `DewMaxGlass.…`).
  @MainActor static func ourGlassBackdrops(in window: NSWindow) -> Int {
    guard let root = (window.contentView?.superview ?? window.contentView)?.layer else { return 0 }
    func count(_ layer: CALayer) -> Int {
      let mine = ((layer.value(forKey: "groupName") as? String)?.hasPrefix("DewMaxGlass.") == true) ? 1 : 0
      return mine + (layer.sublayers ?? []).reduce(0) { $0 + count($1) }
    }
    return count(root)
  }
}
