#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import QuartzCore

/// One sample: each view that comes and goes with the change as drawn (its origin with a slide's translation, its
/// opacity), the page card's frame as drawn, each top bar segment's opacity as drawn (0 while hidden), and the root's
/// width.
private struct ReduceMotionSample {
  let places: [CGPoint]
  let opacities: [Float]
  let card: CGRect
  let segments: [Float]
  let width: CGFloat
}

/// With Reduce Motion on, the sidebar doesn't slide: it crossfades where it shows, in 0.15 s, and nothing else moves
/// (design rule M7). Showing, the page card takes its new width at once and the sidebar fades in; hiding mirrors it: the
/// sidebar (and what of the top bar goes with it) fades out on its own backdrop, the layout held, and only then does the
/// card take its new size, so the sidebar's rows never draw over the page. A show during that fade turns it back. Every
/// way it comes and goes: ⌘S, Focus, the edge reveal and its dismissal, and the pin from the reveal, on both sides, with
/// the address on top and in the sidebar; the strip at the top (with and without its rail) and at the bottom; the right
/// panel (the side home, Downloads and a real Side Page, opening and closing the same way, and a close turned back, the
/// Side Page's page kept through its fade); and a resize
/// into small-window mode, which hides the sidebar at a new size (laid out at once: no hold at the old size). Reduce
/// Motion is the app's stand-in (`Motion.reduceMotionOverride`), so the system's setting stays as it is. Sampled from the
/// presentation tree on every run-loop turn and every 4 ms, so a slide shows as places between the two ends. Runs what
/// the keys run (the commands, `setLeftPanel` for the reveal, as `EdgeReveal` does): no foreground needed.
extension UISuites {
  func addSidebarReduceMotionTests(_ s: E2ESuite) {
    s.test("sidebar: with Reduce Motion it crossfades in place and the page card snaps (⌘S, Focus, the reveal, the pin; left and right)",
           timeout: 240, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try ctx.require(app.preferences.enableAnimations, "animations enabled")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let root = try ctx.unwrap(w.contentView, "window content")
      let savedLayout = E2ESidebarLayout(app.layout)
      let (savedShown, savedFocus, savedPlacement) = (app.layout.showLeftPanel, app.focus.focusMode, app.sidebarPlacement)
      let (savedAddress, savedRow, savedFrame) = (app.preferences.addressBarInSidebar, app.preferences.enableWorkspaceRow, w.frame)
      ctx.onCleanup {
        Motion.reduceMotionOverride = nil
        if app.rightPanel.isShowingOrOpening { app.toggleSplitScreen() }
        w.setFrame(savedFrame, display: true)
        app.setFocusMode(savedFocus)
        app.sidebarPlacement = savedPlacement
        app.setBoolPreference(.addressBarInSidebar, savedAddress)
        if app.preferences.enableWorkspaceRow != savedRow {
          app.preferences.enableWorkspaceRow = savedRow
          app.workspaceRowSettingChanged()
        }
        savedLayout.restore(app.layout)
        app.setLeftPanel(showing: savedShown, floating: savedLayout.floating)
      }
      app.setFocusMode(false)
      app.setBoolPreference(.addressBarInSidebar, false)
      if app.rightPanel.isShowingOrOpening { app.toggleSplitScreen() }
      if w.frame.width < 1200 { w.setFrame(NSRect(x: w.frame.minX, y: w.frame.minY, width: 1200, height: w.frame.height), display: true) }

      @MainActor func find<T: NSView>(_ type: T.Type, in view: NSView, depth: Int = 0) -> T? {
        if let hit = view as? T { return hit }
        guard depth < 4 else { return nil }
        for sub in view.subviews { if let hit = find(type, in: sub, depth: depth + 1) { return hit } }
        return nil
      }
      @MainActor func all<T: NSView>(_ type: T.Type, in view: NSView, depth: Int = 0) -> [T] {
        if let hit = view as? T { return [hit] }
        guard depth < 3 else { return [] }
        return view.subviews.flatMap { all(type, in: $0, depth: depth + 1) }
      }
      let sidebar = try ctx.unwrap(find(Sidebar.self, in: root), "the sidebar view")
      // The main page's card: the first card in the root (the side page's sits in its own host further up).
      let card = try ctx.unwrap(find(PageCard.self, in: root), "the main page's card")
      let topBar = try ctx.unwrap(find(TopBar.self, in: root), "the top bar")
      let sideHost = try ctx.unwrap(find(SideCardHostView.self, in: root), "the right panel's card host")
      // The left segment, the page row's and the right column's (`FlippedSegment`).
      let segments: [NSView] = all(TopBarSegment.self, in: topBar) + all(FlippedSegment.self, in: topBar)
      try ctx.require(segments.count >= 3, "the top bar's segments")
      /// What comes and goes with the change: the sidebar, or the strip's panel and its rail.
      var chrome: [NSView] = [sidebar]

      @MainActor func sample() -> ReduceMotionSample? {
        guard let c = card.layer else { return nil }
        var places: [CGPoint] = [], opacities: [Float] = []
        for view in chrome {
          guard let layer = view.layer else { return nil }
          let shown = layer.presentation() ?? layer
          places.append(CGPoint(x: shown.frame.minX + shown.sublayerTransform.m41, y: shown.frame.minY + shown.sublayerTransform.m42))
          opacities.append(view.isHidden ? 0 : shown.opacity)
        }
        let drawn = segments.map { segment -> Float in
          guard !segment.isHidden, let outer = segment.layer else { return 0 }
          let inner = (segment as? TopBarSegment)?.content.layer
          return (outer.presentation() ?? outer).opacity * (inner.map { ($0.presentation() ?? $0).opacity } ?? 1)
        }
        // The window's width as drawn: a sample in the turn of a resize, before its layout's commit, has the new model
        // width over the old drawing.
        let drawnWidth = root.layer.map { ($0.presentation() ?? $0).bounds.width } ?? root.bounds.width
        return ReduceMotionSample(places: places, opacities: opacities, card: (c.presentation() ?? c).frame, segments: drawn,
                                  width: drawnWidth)
      }
      /// Waits until every tracked layer's animations have finished and geometry/opacities are stable across three
      /// consecutive 15 ms ticks (at most 0.6 s), instead of sleeping blindly.
      @MainActor func settle() async {
        func animating() -> Bool {
          for view in chrome {
            if let keys = view.layer?.animationKeys(), !keys.isEmpty { return true }
          }
          for seg in segments {
            if let keys = seg.layer?.animationKeys(), !keys.isEmpty { return true }
            if let keys = (seg as? TopBarSegment)?.content.layer?.animationKeys(), !keys.isEmpty { return true }
          }
          return false
        }
        func sameSample(_ a: ReduceMotionSample, _ b: ReduceMotionSample) -> Bool {
          a.places.count == b.places.count && a.opacities == b.opacities && a.segments == b.segments
            && near(a.card, b.card) && abs(a.width - b.width) < 0.5
            && zip(a.places, b.places).allSatisfy { near($0, $1) }
        }
        let deadline = CACurrentMediaTime() + 0.6
        var last: ReduceMotionSample?
        var quiet = 0
        while CACurrentMediaTime() < deadline {
          let now = sample()
          if animating() || now == nil {
            quiet = 0
            last = now
          } else if let prev = last, let now, sameSample(prev, now) {
            quiet += 1
            if quiet >= 3 { break }
          } else {
            quiet = 0
            last = now
          }
          await ctx.sleep(0.015)
        }
      }
      func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5 && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
      }
      func near(_ a: CGPoint, _ b: CGPoint) -> Bool { abs(a.x - b.x) < 0.5 && abs(a.y - b.y) < 0.5 }
      func between(_ v: CGFloat, _ a: CGFloat, _ b: CGFloat) -> Bool { v > min(a, b) + 0.5 && v < max(a, b) - 0.5 }

      /// Samples from `change` until the 0.15 s crossfade has finished (up to 0.6 s on a loaded host).
      @MainActor func follow(until reached: (@MainActor () -> Bool)? = nil,
                             _ change: @MainActor () async -> Void) async -> (samples: [ReduceMotionSample], fades: [CFTimeInterval]) {
        var samples: [ReduceMotionSample] = []
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, _ in
          MainActor.assumeIsolated { if let s = sample() { samples.append(s) } }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        await change()
        var fades: [CFTimeInterval] = []
        let t0 = CACurrentMediaTime()
        var quiet = 0
        while CACurrentMediaTime() - t0 < 0.6 {
          if let s = sample() { samples.append(s) }
          var active = false
          for layer in chrome.compactMap(\.layer) {
            for key in layer.animationKeys() ?? [] {
              active = true
              if let a = layer.animation(forKey: key) as? CABasicAnimation, a.keyPath == "opacity" { fades.append(a.duration) }
            }
          }
          let elapsed = CACurrentMediaTime() - t0
          if elapsed >= 0.22 && !active && (reached?() ?? true) {
            quiet += 1
            if quiet >= 4 { break }
          } else {
            quiet = 0
          }
          await ctx.sleep(0.004)
        }
        CFRunLoopObserverInvalidate(observer)
        return (samples, fades)
      }

      /// Runs `change`, samples until it has settled, and checks it moved nothing and faded what came or went on the
      /// crossfade's 0.15 s; when the card grows (a hide), that it grew only once what left (and the top bar's segments
      /// that went with it) was clear.
      @MainActor func check(_ name: String, fades: Bool, _ change: @MainActor () -> Void,
                            until reached: @escaping @MainActor () -> Bool) async throws {
        await settle()
        let before = try ctx.unwrap(sample(), "\(name): a sample before")
        let (samples, fadeLengths) = await follow(until: reached) { change() }
        try await ctx.waitUntil("\(name): the change happened", timeout: 3) { reached() }
        await settle()
        let after = try ctx.unwrap(sample(), "\(name): a sample after")
        // Ignore samples where the chrome view is completely hidden (`opacity == 0`, e.g. `SideCardHost.place`
        // updating its offscreen park offset when switching between panel widths during step 1 of an open).
        let slid = samples.filter { s in
          s.places.indices.contains {
            s.opacities[$0] > 0 && (between(s.places[$0].x, before.places[$0].x, after.places[$0].x)
              || between(s.places[$0].y, before.places[$0].y, after.places[$0].y))
          }
        }
        let resized = samples.filter { between($0.card.width, before.card.width, after.card.width) || between($0.card.minX, before.card.minX, after.card.minX)
          || between($0.card.height, before.card.height, after.card.height) || between($0.card.minY, before.card.minY, after.card.minY) }
        let fading = samples.filter { s in s.opacities.contains { $0 > 0.05 && $0 < 0.95 } }
        let grows = after.card.width > before.card.width + 0.5 || after.card.height > before.card.height + 0.5
        // What left (moved past the edge), still drawn where it showed, or a top bar segment that went, still drawn.
        let left = before.places.indices.filter { !near(before.places[$0], after.places[$0]) }
        let gone = after.segments.indices.filter { after.segments[$0] == 0 && before.segments[$0] > 0 }
        let overPage = samples.filter { s in
          near(s.card, after.card) && (left.contains { near(s.places[$0], before.places[$0]) && s.opacities[$0] > 0.02 }
            || gone.contains { s.segments[$0] > 0.02 })
        }
        ctx.log("\(name): \(before.places) → \(after.places), card \(NSStringFromRect(before.card)) → \(NSStringFromRect(after.card)); "
                + "\(samples.count) samples, \(slid.count) mid-slide, \(resized.count) mid-resize, \(fading.count) mid-fade, "
                + (grows ? "\(overPage.count) drawn over the grown card, " : "") + "segments gone \(gone), "
                + "fades \(fadeLengths.map { String(format: "%.3f", $0) }.prefix(3))")
        ctx.expect(slid.isEmpty, "\(name): nothing slides", "\(slid.prefix(5).map(\.places))")
        ctx.expect(resized.isEmpty, "\(name): the page card takes its new size at once", "\(resized.prefix(5).map { NSStringFromRect($0.card) })")
        ctx.expect(after.opacities.allSatisfy { $0 == 1 || $0 == 0 }, "\(name): what's left ends whole", "\(after.opacities)")
        if fades {
          ctx.expect(!fading.isEmpty, "\(name): it crossfades", "opacities \(samples.prefix(40).map(\.opacities))")
          ctx.expect(!fadeLengths.isEmpty && fadeLengths.allSatisfy { abs($0 - 0.15) < 0.001 }, "\(name): the fade is 0.15 s", "\(fadeLengths.prefix(3))")
        }
        if grows {
          ctx.expect(overPage.isEmpty, "\(name): the card grows only once what left, and what went with it, is clear",
                     "\(overPage.prefix(5).map { "card \(NSStringFromRect($0.card)), opacities \($0.opacities), segments \($0.segments)" })")
          ctx.expect(samples.contains { near($0.card, before.card) && $0.opacities.contains { $0 > 0.05 && $0 < 0.95 } },
                     "\(name): it fades out with the old layout held")
        }
      }

      Motion.reduceMotionOverride = true
      for (placement, inSidebar) in [(SidebarPlacement.left, false), (.right, false), (.left, true), (.right, true)] {
        let side = (placement == .left ? "left" : "right") + (inSidebar ? ", address in the sidebar" : "")
        app.setBoolPreference(.addressBarInSidebar, inSidebar)
        app.sidebarPlacement = placement
        app.setLeftPanel(showing: true, floating: false)
        try await ctx.waitUntil("\(side): the sidebar is docked and shown", timeout: 3) { sidebar.isShownOnScreen }
        // With the address in the sidebar, ⌘S hides it into Focus.
        try await check("\(side) ⌘S hide", fades: true, { env.run(.toggleLeftPanel) }, until: { !sidebar.isShownOnScreen })
        try await check("\(side) ⌘S show", fades: true, { env.run(.toggleLeftPanel) }, until: { sidebar.isShownOnScreen })
        guard !inSidebar else { continue }
        try await check("\(side) Focus on", fades: true, { env.run(.focusMode) }, until: { app.focus.focusMode && !sidebar.isShownOnScreen })
        try await check("\(side) Focus off", fades: true, { env.run(.focusMode) }, until: { !app.focus.focusMode && sidebar.isShownOnScreen })

        // ⌘S again while the hide fades: it turns back from where it shows, and the card never moves.
        await settle()
        let shown = try ctx.unwrap(sample(), "\(side) turned back: a sample before")
        let (back, _) = await follow {
          env.run(.toggleLeftPanel)
          await ctx.sleep(0.05)
          env.run(.toggleLeftPanel)
        }
        await settle()
        let end = try ctx.unwrap(sample(), "\(side) turned back: a sample after")
        ctx.log("\(side) turned back: \(back.count) samples, lowest opacity \(back.compactMap(\.opacities.first).min() ?? 1)")
        ctx.expect(sidebar.isShownOnScreen && end.opacities == [1] && near(end.places[0], shown.places[0]),
                   "\(side) turned back: the sidebar ends shown, whole")
        ctx.expect(back.allSatisfy { near($0.card, shown.card) }, "\(side) turned back: the card never moves",
                   "\(back.filter { !near($0.card, shown.card) }.prefix(3).map { NSStringFromRect($0.card) })")
        ctx.expect(back.allSatisfy { near($0.places[0], shown.places[0]) }, "\(side) turned back: the sidebar stays in place")
        ctx.expect(end.segments == shown.segments, "\(side) turned back: the top bar is as it was", "\(shown.segments) → \(end.segments)")

        // Hidden with the floating panel on, as the edge reveal leaves it; then the reveal, its dismissal and the pin.
        try await check("\(side) hide to floating", fades: true, { app.setLeftPanel(showing: false, floating: true) },
                        until: { !sidebar.isShownOnScreen })
        try await check("\(side) edge reveal", fades: true, { app.setLeftPanel(showing: true, floating: true) }, until: { sidebar.isShownOnScreen })
        try await check("\(side) reveal dismissed", fades: true, { app.setLeftPanel(showing: false, floating: true) },
                        until: { !sidebar.isShownOnScreen })
        app.setLeftPanel(showing: true, floating: true)
        try await check("\(side) pin from the reveal", fades: false, { env.run(.toggleLeftPanel) },
                        until: { !app.layout.leftPanelFloatingEnabled && sidebar.isShownOnScreen })
        ctx.capture(w, "reduce-motion-\(side)-docked")
      }
      app.setBoolPreference(.addressBarInSidebar, false)

      // The right panel (⌘→: the side home; Downloads), the sidebar docked on the left: its card fades in where it rests
      // while the main card takes its new width at once; closing, it fades out with the layout held, then the main card
      // grows. ⌘→ again 50 ms into a close turns it back, the main card never moving.
      app.sidebarPlacement = .left
      app.setLeftPanel(showing: true, floating: false)
      try await ctx.waitUntil("right panel: the sidebar is docked and shown", timeout: 3) { sidebar.isShownOnScreen }
      chrome = [sideHost]
      for downloads in [false, true] {
        let name = downloads ? "Downloads" : "side home"
        @MainActor func toggle() { if downloads { app.toggleSideView(.downloadManager) } else { app.toggleSplitScreen() } }
        try await check("right panel, \(name): open", fades: true, { toggle() }, until: { sideHost.landed })
        try await check("right panel, \(name): close", fades: true, { toggle() }, until: { sideHost.phase == .hidden })
      }
      app.toggleSplitScreen()
      try await ctx.waitUntil("right panel turned back: open", timeout: 3) { sideHost.landed }
      await settle()
      let open = try ctx.unwrap(sample(), "right panel turned back: a sample before")
      let (backAgain, _) = await follow {
        app.toggleSplitScreen()
        await ctx.sleep(0.05)
        app.toggleSplitScreen()
      }
      await settle()
      let reopened = try ctx.unwrap(sample(), "right panel turned back: a sample after")
      ctx.log("right panel turned back: \(backAgain.count) samples, lowest opacity \(backAgain.compactMap(\.opacities.first).min() ?? 1)")
      ctx.expect(sideHost.landed && reopened.opacities == [1] && near(reopened.places[0], open.places[0]),
                 "right panel turned back: the panel ends open, whole, in place")
      ctx.expect(backAgain.allSatisfy { near($0.card, open.card) }, "right panel turned back: the main card never moves",
                 "\(backAgain.filter { !near($0.card, open.card) }.prefix(3).map { NSStringFromRect($0.card) })")
      ctx.expect(backAgain.allSatisfy { near($0.places[0], open.places[0]) }, "right panel turned back: the panel never slides")
      app.toggleSplitScreen()
      try await ctx.waitUntil("right panel: closed again", timeout: 3) { sideHost.phase == .hidden }

      // A real Side Page (a page attached beside the main one): its card fades with the host, its page kept in the window
      // until the close's fade has ended, its open's two steps (the page, then the width) laid out at once.
      let t = try await ctx.workspace(d, "Reduce side", tree: [("m", []), ("s", [])],
                                      urls: [try ctx.fixture("/theme/red.html"), try ctx.fixture("/theme/blue.html")])
      try await ctx.clickRow(d, w, t["m"])
      try await ctx.waitUntil("Side Page: the main page shows", timeout: 10) { ctx.isDisplayed(d, w, t["m"]) }
      let sideTab = try ctx.unwrap(app.library.workspaces.flatMap(\.tabs).first { $0.id.uuidString == t["s"] }, "the side page")
      @MainActor func sidePageInWindow() -> Bool { app.runtime.browser(for: sideTab)?.view.window === w }
      app.actions.toggleTabInSideView(sideTab)
      if !app.rightPanel.showing { app.effects.setSplitScreen(open: true) }
      try await ctx.waitUntil("Side Page: it shows", timeout: 10) { sideHost.landed && app.displayedSecondaryTab === sideTab && sidePageInWindow() }
      try await check("right panel, Side Page: close", fades: true, { app.toggleSplitScreen() }, until: { sideHost.phase == .hidden })
      try await check("right panel, Side Page: open", fades: true, { app.toggleSplitScreen() },
                      until: { sideHost.landed && app.displayedSecondaryTab === sideTab && sidePageInWindow() })
      await settle()
      let paired = try ctx.unwrap(sample(), "Side Page turned back: a sample before")
      var keptMidFade: Bool?
      let (sideBack, _) = await follow {
        app.toggleSplitScreen()
        await ctx.sleep(0.05)
        // Mid-fade: still leaving, its page still in the window.
        keptMidFade = sideHost.phase == .leaving && sidePageInWindow()
        app.toggleSplitScreen()
      }
      await settle()
      let rejoined = try ctx.unwrap(sample(), "Side Page turned back: a sample after")
      ctx.log("Side Page turned back: \(sideBack.count) samples, lowest opacity \(sideBack.compactMap(\.opacities.first).min() ?? 1), "
              + "kept mid-fade \(String(describing: keptMidFade))")
      ctx.expect(keptMidFade == true, "Side Page: closing, its page stays in the window while the card fades")
      ctx.expect(sideHost.landed && app.displayedSecondaryTab === sideTab && sidePageInWindow() && rejoined.opacities == [1],
                 "Side Page turned back: open again, whole, its page shown")
      ctx.expect(sideBack.allSatisfy { near($0.card, paired.card) }, "Side Page turned back: the main card never moves",
                 "\(sideBack.filter { !near($0.card, paired.card) }.prefix(3).map { NSStringFromRect($0.card) })")
      ctx.expect(sideBack.allSatisfy { near($0.places[0], paired.places[0]) }, "Side Page turned back: the card never slides")
      app.toggleSplitScreen()
      try await ctx.waitUntil("Side Page: closed again", timeout: 3) { sideHost.phase == .hidden }
      chrome = [sidebar]

      // Narrowed into small-window mode, the docked sidebar hides at the new size: laid out at once, the card never past
      // the window's edge (no hold of the old layout at the new size).
      app.sidebarPlacement = .left
      app.setLeftPanel(showing: true, floating: false)
      try await ctx.waitUntil("small window: the sidebar is docked and shown", timeout: 3) { sidebar.isShownOnScreen }
      await settle()
      let wide = w.frame
      let (narrowing, _) = await follow {
        w.setFrame(NSRect(x: wide.minX, y: wide.minY, width: LayoutState.smallWindowWidthThreshold - 10, height: wide.height), display: true)
      }
      let past = narrowing.filter { $0.card.maxX > $0.width + 0.5 }
      ctx.log("small window: \(narrowing.count) samples, \(past.count) with the card past the window's edge; small \(app.layout.isSmallWindow)")
      ctx.expect(app.layout.isSmallWindow && !sidebar.isShownOnScreen, "small window: the sidebar hides")
      ctx.expect(past.isEmpty, "small window: the card never stands past the window's edge",
                 "\(past.prefix(3).map { "card \(NSStringFromRect($0.card)) in \($0.width)" })")
      w.setFrame(wide, display: true)
      await settle()

      // The strip, docked at the top (without and with its rail, the workspace column) and at the bottom. The rail is
      // Classic sidebar's (the workspace row off), which needs its switch shown.
      await ctx.classicSidebarSwitchShown()
      for (placement, rail) in [(SidebarPlacement.top, false), (.top, true), (.bottom, false)] {
        let name = (placement == .top ? "strip at the top" : "strip at the bottom") + (rail ? " with its rail" : "")
        if app.preferences.enableWorkspaceRow == rail {
          app.preferences.enableWorkspaceRow = !rail
          app.workspaceRowSettingChanged()
        }
        app.sidebarPlacement = placement
        app.setLeftPanel(showing: true, floating: false)
        try await ctx.waitUntil("\(name): the strip", timeout: 4) { find(SidebarStrip.self, in: root) != nil }
        let strip = try ctx.unwrap(find(SidebarStrip.self, in: root), "\(name): the strip")
        try await ctx.waitUntil("\(name): docked and shown", timeout: 4) { strip.isShownOnScreen }
        let panel = try ctx.unwrap(find(SidebarStrip.Panel.self, in: strip), "\(name): its panel")
        if rail {
          try await ctx.waitUntil("\(name): the rail", timeout: 4) { find(SidebarRail.self, in: strip).map { !$0.isHidden && $0.isShownOnScreen } ?? false }
        }
        chrome = [panel] + (rail ? find(SidebarRail.self, in: strip).map { [$0] } ?? [] : [])
        try await check("\(name) ⌘S hide", fades: true, { env.run(.toggleLeftPanel) }, until: { !strip.isShownOnScreen })
        try await check("\(name) ⌘S show", fades: true, { env.run(.toggleLeftPanel) }, until: { strip.isShownOnScreen })
        // Fading out it takes no clicks where it still shows (its panel and rail), as a slide out takes none.
        await settle()
        @MainActor func hits(_ view: NSView) -> Bool {
          guard let superview = view.superview else { return false }
          let center = superview.convert(NSPoint(x: view.frame.midX, y: view.frame.midY), to: strip.superview)
          return strip.hitTest(center).map { $0.isDescendant(of: view) } ?? false
        }
        try ctx.require(chrome.allSatisfy { hits($0) }, "\(name): shown, it takes clicks")
        env.run(.toggleLeftPanel)
        await ctx.sleep(0.03)   // the change laid out, the 0.15 s fade under way
        let clickable = chrome.filter { hits($0) }
        ctx.expect(chrome.allSatisfy { ($0.layer?.presentation()?.opacity ?? 0) > 0.02 } && clickable.isEmpty,
                   "\(name): fading out it takes no clicks", "\(clickable.count) of \(chrome.count) still take them")
        try await ctx.waitUntil("\(name): hidden", timeout: 3) { !strip.isShownOnScreen }
        await settle()
        env.run(.toggleLeftPanel)
        try await ctx.waitUntil("\(name): shown again", timeout: 3) { strip.isShownOnScreen }
        try await check("\(name) Focus on", fades: true, { env.run(.focusMode) }, until: { app.focus.focusMode && !strip.isShownOnScreen })
        try await check("\(name) Focus off", fades: true, { env.run(.focusMode) }, until: { !app.focus.focusMode && strip.isShownOnScreen })
      }
      chrome = [sidebar]

      // Reduce Motion off: the same ⌘S slides (what the checks above would see on a build that still slides).
      Motion.reduceMotionOverride = false
      app.sidebarPlacement = .left
      app.setLeftPanel(showing: true, floating: false)
      try await ctx.waitUntil("Reduce Motion off: the sidebar is docked and shown", timeout: 3) { sidebar.isShownOnScreen }
      await settle()
      let shownX = try ctx.unwrap(sample(), "a sample before the slide").places[0].x
      env.run(.toggleLeftPanel)
      var midway = 0
      let t0 = CACurrentMediaTime()
      while CACurrentMediaTime() - t0 < 0.5 {
        if let s = sample(), s.places[0].x < shownX - 2, s.places[0].x > -(sidebar.frame.width + Sidebar.shadowReach) + 2 { midway += 1 }
        await ctx.sleep(0.004)
      }
      ctx.expect(midway > 0, "Reduce Motion off: ⌘S still slides the sidebar", "\(midway) samples mid-slide")
      env.run(.toggleLeftPanel)
      await settle()
    }
  }
}
