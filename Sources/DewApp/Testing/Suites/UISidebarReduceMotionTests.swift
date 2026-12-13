#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import QuartzCore

/// One sample: the sidebar as drawn (its x with the slide's translation, its opacity), the page card's frame as drawn,
/// and each top bar segment's opacity as drawn (0 while hidden).
private struct ReduceMotionSample { let x: CGFloat; let opacity: Float; let card: CGRect; let segments: [Float] }

/// With Reduce Motion on, the sidebar doesn't slide: it crossfades where it shows, in 0.15 s, and nothing else moves
/// (design rule M7). Showing, the page card takes its new width at once and the sidebar fades in; hiding mirrors it: the
/// sidebar (and what of the top bar goes with it) fades out on its own backdrop, the layout held, and only then does the
/// card take its new width, so the sidebar's rows never draw over the page. A show during that fade turns it back. Every
/// way it comes and goes: ⌘S, Focus, the edge reveal and its dismissal, and the pin from the reveal, on both sides.
/// Reduce Motion is the app's stand-in (`Motion.reduceMotionOverride`), so the system's setting stays as it is. Sampled
/// from the presentation tree on every run-loop turn and every 4 ms, so a slide shows as places between the two ends.
/// Runs what the keys run (the commands, `setLeftPanel` for the reveal, as `EdgeReveal` does): no foreground needed.
extension UISuites {
  func addSidebarReduceMotionTests(_ s: E2ESuite) {
    s.test("sidebar: with Reduce Motion it crossfades in place and the page card snaps (⌘S, Focus, the reveal, the pin; left and right)",
           timeout: 120, requires: [.shellDriver, .fixtures]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try ctx.require(app.preferences.enableAnimations, "animations enabled")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let root = try ctx.unwrap(w.contentView, "window content")
      let savedLayout = E2ESidebarLayout(app.layout)
      let (savedShown, savedFocus, savedPlacement) = (app.layout.showLeftPanel, app.focus.focusMode, app.sidebarPlacement)
      let savedAddress = app.preferences.addressBarInSidebar
      ctx.onCleanup {
        Motion.reduceMotionOverride = nil
        app.setFocusMode(savedFocus)
        app.sidebarPlacement = savedPlacement
        app.setBoolPreference(.addressBarInSidebar, savedAddress)
        savedLayout.restore(app.layout)
        app.setLeftPanel(showing: savedShown, floating: savedLayout.floating)
      }
      app.setFocusMode(false)
      app.setBoolPreference(.addressBarInSidebar, false)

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
      let segments = all(TopBarSegment.self, in: topBar)
      try ctx.require(!segments.isEmpty, "the top bar's segments")

      @MainActor func sample() -> ReduceMotionSample? {
        guard let s = sidebar.layer, let c = card.layer else { return nil }
        let shown = s.presentation() ?? s, cardShown = c.presentation() ?? c
        let drawn = segments.map { segment -> Float in
          guard !segment.isHidden, let outer = segment.layer, let inner = segment.content.layer else { return 0 }
          return (outer.presentation() ?? outer).opacity * (inner.presentation() ?? inner).opacity
        }
        return ReduceMotionSample(x: shown.frame.minX + shown.sublayerTransform.m41, opacity: shown.opacity,
                                  card: cardShown.frame, segments: drawn)
      }
      @MainActor func settle() async { await ctx.sleep(0.6) }
      func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5 && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
      }

      /// Samples from `change` until it has settled.
      @MainActor func follow(_ change: @MainActor () async -> Void) async -> (samples: [ReduceMotionSample], fades: [CFTimeInterval]) {
        var samples: [ReduceMotionSample] = []
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, _ in
          MainActor.assumeIsolated { if let s = sample() { samples.append(s) } }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        await change()
        var fades: [CFTimeInterval] = []
        let t0 = CACurrentMediaTime()
        while CACurrentMediaTime() - t0 < 0.6 {
          if let s = sample() { samples.append(s) }
          for key in sidebar.layer?.animationKeys() ?? [] {
            if let a = sidebar.layer?.animation(forKey: key) as? CABasicAnimation, a.keyPath == "opacity" { fades.append(a.duration) }
          }
          await ctx.sleep(0.004)
        }
        CFRunLoopObserverInvalidate(observer)
        return (samples, fades)
      }

      /// Runs `change`, samples until it has settled, and checks it moved nothing and faded the sidebar (when it came or
      /// went) on the crossfade's 0.15 s; when the card grows (a hide), that it grew only once the sidebar, and the top
      /// bar's segments that went with it, were clear.
      @MainActor func check(_ name: String, fades: Bool, _ change: @MainActor () -> Void,
                            until reached: @MainActor () -> Bool) async throws {
        await settle()
        let before = try ctx.unwrap(sample(), "\(name): a sample before")
        let (samples, fadeLengths) = await follow { change() }
        try await ctx.waitUntil("\(name): the change happened", timeout: 3) { reached() }
        await settle()
        let after = try ctx.unwrap(sample(), "\(name): a sample after")
        func between(_ v: CGFloat, _ a: CGFloat, _ b: CGFloat) -> Bool { v > min(a, b) + 0.5 && v < max(a, b) - 0.5 }
        let slid = samples.filter { between($0.x, before.x, after.x) }
        let resized = samples.filter { between($0.card.width, before.card.width, after.card.width) || between($0.card.minX, before.card.minX, after.card.minX)
          || between($0.card.height, before.card.height, after.card.height) }
        let fading = samples.filter { $0.opacity > 0.05 && $0.opacity < 0.95 }
        let grows = after.card.width > before.card.width + 0.5 || after.card.height > before.card.height + 0.5
        // The card at its new size while the sidebar still draws where it showed, or a segment that went still draws.
        let gone = after.segments.indices.filter { after.segments[$0] == 0 && before.segments[$0] > 0 }
        let overPage = samples.filter { s in
          near(s.card, after.card) && (abs(s.x - before.x) < 0.5 && s.opacity > 0.02 || gone.contains { s.segments[$0] > 0.02 })
        }
        ctx.log("\(name): sidebar x \(before.x) → \(after.x), card \(NSStringFromRect(before.card)) → \(NSStringFromRect(after.card)); "
                + "\(samples.count) samples, \(slid.count) mid-slide, \(resized.count) mid-resize, \(fading.count) mid-fade, "
                + "\(overPage.count) drawn over the grown card, segments gone \(gone), fades \(fadeLengths.map { String(format: "%.3f", $0) }.prefix(3))")
        ctx.expect(slid.isEmpty, "\(name): the sidebar doesn't slide", "\(slid.prefix(5).map(\.x))")
        ctx.expect(resized.isEmpty, "\(name): the page card takes its new size at once", "\(resized.prefix(5).map { NSStringFromRect($0.card) })")
        ctx.expect(after.opacity == 1, "\(name): the sidebar ends whole", "\(after.opacity)")
        if fades {
          ctx.expect(!fading.isEmpty, "\(name): the sidebar crossfades", "opacities \(samples.prefix(40).map { String(format: "%.2f", $0.opacity) })")
          ctx.expect(!fadeLengths.isEmpty && fadeLengths.allSatisfy { abs($0 - 0.15) < 0.001 }, "\(name): the fade is 0.15 s", "\(fadeLengths.prefix(3))")
        }
        if grows {
          ctx.expect(overPage.isEmpty, "\(name): the card grows only once the sidebar and what went with it are clear",
                     "\(overPage.prefix(5).map { "card \(NSStringFromRect($0.card)), sidebar \($0.opacity), segments \($0.segments)" })")
          ctx.expect(samples.contains { near($0.card, before.card) && $0.opacity > 0.05 && $0.opacity < 0.95 },
                     "\(name): the sidebar fades out with the old layout held")
        }
      }

      Motion.reduceMotionOverride = true
      for placement in [SidebarPlacement.left, .right] {
        let side = placement == .left ? "left" : "right"
        app.sidebarPlacement = placement
        app.setLeftPanel(showing: true, floating: false)
        try await ctx.waitUntil("\(side): the sidebar is docked and shown", timeout: 3) { sidebar.isShownOnScreen }
        try await check("\(side) ⌘S hide", fades: true, { env.run(.toggleLeftPanel) }, until: { !sidebar.isShownOnScreen })
        try await check("\(side) ⌘S show", fades: true, { env.run(.toggleLeftPanel) }, until: { sidebar.isShownOnScreen })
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
        ctx.log("\(side) turned back: \(back.count) samples, lowest opacity \(back.map(\.opacity).min() ?? 1)")
        ctx.expect(sidebar.isShownOnScreen && end.opacity == 1 && abs(end.x - shown.x) < 0.5, "\(side) turned back: the sidebar ends shown, whole")
        ctx.expect(back.allSatisfy { near($0.card, shown.card) }, "\(side) turned back: the card never moves",
                   "\(back.filter { !near($0.card, shown.card) }.prefix(3).map { NSStringFromRect($0.card) })")
        ctx.expect(back.allSatisfy { abs($0.x - shown.x) < 0.5 }, "\(side) turned back: the sidebar stays in place")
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

      // Reduce Motion off: the same ⌘S slides (what the checks above would see on a build that still slides).
      Motion.reduceMotionOverride = false
      app.sidebarPlacement = .left
      await settle()
      let shownX = try ctx.unwrap(sample(), "a sample before the slide").x
      env.run(.toggleLeftPanel)
      var midway = 0
      let t0 = CACurrentMediaTime()
      while CACurrentMediaTime() - t0 < 0.5 {
        if let s = sample(), s.x < shownX - 2, s.x > -(sidebar.frame.width + Sidebar.shadowReach) + 2 { midway += 1 }
        await ctx.sleep(0.004)
      }
      ctx.expect(midway > 0, "Reduce Motion off: ⌘S still slides the sidebar", "\(midway) samples mid-slide")
      env.run(.toggleLeftPanel)
      await settle()
    }
  }
}
