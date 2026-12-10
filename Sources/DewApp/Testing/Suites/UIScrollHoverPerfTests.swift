#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import QuartzCore
import DewCore

/// The cost of `ScrollHover` while lists scroll under a still pointer: the strip's pills sideways, a long Dew menu and a
/// long Settings list (Site settings with 500 sites). Each scrolls by trackpad-sized steps at 120 a second, 2 s one way
/// and 2 s back, five times. It records the main thread's time to handle each scroll event (the event's dispatch, with
/// the clip's bounds change and the hover's sample), the display link's frame intervals and hitches (a gap past 1.5 × the
/// screen's interval), and how often the hover moved. A reading, not a check: it runs only when named
/// (`uiperf-scroll-hover`), in an exclusive run, main against a change on one machine.
final class UIScrollHoverPerfSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("uiperf-scroll-hover", explicitOnly: true) { s in
      s.summary = "Lists scrolled under a still pointer: event handling time, frame intervals and hitches (comparisons)."
      UISuites().addScrollHoverPerfTests(s)
    }]
  }
}

extension UISuites {
  func addScrollHoverPerfTests(_ s: E2ESuite) {
    s.test("scroll hover perf: the strip's pills scrolled sideways under a still pointer", timeout: 240,
           requires: [.shellDriver, .fixtures]) { ctx in
      let t = try await self.topStrip(ctx, tree: (1...60).map { ("p\($0)", []) }, folder: [])
      let w = t.w
      try workspaceRowOn(ctx, t.app)
      t.app.sidebarPlacement = .top
      t.app.setLeftPanel(showing: true, floating: false)
      await ctx.sleep(1)
      @MainActor func views<V: NSView>(_ type: V.Type, in root: NSView) -> [V] {
        (root as? V).map { [$0] } ?? root.subviews.flatMap { views(type, in: $0) }
      }
      let root = try ctx.unwrap(w.contentView, "window content")
      let strip = try ctx.unwrap(views(StripPills.self, in: root).first, "pill row")
      let scroll = try ctx.unwrap(views(NSScrollView.self, in: strip).first, "pill scroll")
      scroll.contentView.scroll(to: .zero)
      scroll.reflectScrolledClipView(scroll.contentView)
      let frame = scroll.convert(scroll.bounds, to: nil)
      let point = NSPoint(x: frame.minX + 150, y: frame.midY)
      await ScrollHoverPerf.run(ctx, "strip", window: w, scroll: scroll, at: point, sideways: true)
    }

    s.test("scroll hover perf: a 300-row Dew menu scrolled under a still pointer", timeout: 240, requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let items = (1...300).map { n in DewMenuItem.button("Menu row \(n)") {} }
      let list = DewMenuList(app: app, items: items, id: "e2e.scrollHover.perfMenu", label: "Scroll hover perf", wholeRows: true)
      list.present(from: try ctx.unwrap(w.contentView, "anchor")) {}
      ctx.onCleanup { list.close() }
      try await ctx.waitUntil("the menu shows", timeout: 3) { list.window?.isVisible == true }
      let menu = try ctx.unwrap(list.window, "menu window")
      ctx.env.registerOwnWindow(menu)
      @MainActor func scrolls(in view: NSView) -> [NSScrollView] {
        view.subviews.flatMap { ($0 as? NSScrollView).map { [$0] } ?? scrolls(in: $0) }
      }
      let scroll = try ctx.unwrap(scrolls(in: list).first, "the menu's scroll view")
      await ctx.sleep(0.5)
      let frame = scroll.convert(scroll.bounds, to: nil)
      await ScrollHoverPerf.run(ctx, "menu", window: menu, scroll: scroll, at: NSPoint(x: frame.midX, y: frame.midY), sideways: false)
    }

    s.test("scroll hover perf: Site settings with 500 sites scrolled under a still pointer", timeout: 240, requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let sites = try ctx.unwrap(app.commandSystem?.sitePreferences, "the site settings store")
      let added = (0..<500).map { PagePreference(host: String(format: "e2e-perf-%03d.example", $0)) }
      for preference in added { sites.store.add(preference) }
      ctx.onCleanup {
        PreferencesView.sheets(for: env)?.closeSheet()
        env.modals.dismiss()
        for preference in added { sites.store.remove(preference) }
      }
      env.modals.present(.accountPreferences(.websiteSettings(.settings)))
      try await ctx.waitUntil("Settings open", timeout: 3) { PreferencesView.sheets(for: env) != nil }
      let list = SitePreferencesList(sites: sites, env: env, app: app, initialSelection: .defaultRow, showsTitle: false)
      PreferencesView.sheets(for: env)?.present(sheet: SettingsSheet(id: "siteSettings", kind: .panel(title: "Site settings", content: list,
                                                                                                         footer: nil)), animated: false)
      @MainActor func scrolls(in view: NSView) -> [NSScrollView] {
        view.subviews.flatMap { ($0 as? NSScrollView).map { [$0] } ?? scrolls(in: $0) }
      }
      try await ctx.waitUntil("the sheet is up with its sites", timeout: 8) {
        scrolls(in: list).contains { ($0.documentView?.frame.height ?? 0) > 400 * 20 }
      }
      await ctx.sleep(0.5)
      let scroll = try ctx.unwrap(scrolls(in: list).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) },
                                  "the sites' scroll view")
      let frame = scroll.convert(scroll.bounds, to: nil)
      await ScrollHoverPerf.run(ctx, "sites", window: w, scroll: scroll, at: NSPoint(x: frame.midX, y: frame.midY), sideways: false)
    }
  }
}

@MainActor
enum ScrollHoverPerf {
  /// Five sweeps of 2 s each way at 120 steps a second, the pointer resting at `point`; metrics named `scrollhover.NAME.…`.
  static func run(_ ctx: E2EContext, _ name: String, window: NSWindow, scroll: NSScrollView, at point: NSPoint, sideways: Bool) async {
    await E2EInput.hover(to: point, in: window)
    await ctx.sleep(0.3)
    let content = window.contentView ?? scroll
    let timer = E2EFrameTimer()
    var eventMs: [Double] = []
    var hoverChanges = 0
    var lastUnder: ObjectIdentifier?
    let clip = scroll.contentView
    let reach = sideways ? max(0, (scroll.documentView?.frame.width ?? 0) - clip.bounds.width)
                         : max(0, (scroll.documentView?.frame.height ?? 0) - clip.bounds.height)
    // 2 s at 120 steps a second each way, no further than the list goes.
    let step = min(6, reach / 240)
    ctx.log("\(name): reach \(Int(reach)) pt, step \(step) pt, refresh \(window.screen?.maximumFramesPerSecond ?? 0) fps")
    timer.start(on: content, capacity: 8192)
    let from = CACurrentMediaTime()
    for _ in 0..<5 {
      for sign in [CGFloat(-1), 1] {
        let t0 = E2EInput.now
        for k in 1...240 {
          let delta = sign * step
          let start = CACurrentMediaTime()
          E2EInput.scroll(dx: sideways ? delta : 0, dy: sideways ? 0 : delta, at: point, in: window)
          eventMs.append((CACurrentMediaTime() - start) * 1000)
          // What the window says is under the pointer now: a change counts as the hover moving.
          let hit = window.contentView?.hitTest(window.contentView?.superview?.convert(point, from: nil) ?? point).map(ObjectIdentifier.init)
          if hit != lastUnder { hoverChanges += 1; lastUnder = hit }
          let wait = t0 + Double(k) / 120 - E2EInput.now
          if wait > 0 { await E2EInput.settle(wait) } else { await Task.yield() }
        }
      }
    }
    await ctx.sleep(0.3)
    let to = CACurrentMediaTime()
    _ = timer.stop()
    let frames = timer.intervals(from: from, to: to)
    let refresh = timer.refreshMs
    let hitches = frames.filter { $0 > refresh * 1.5 }.count
    ctx.metric("scrollhover.\(name).event_ms", samples: eventMs, keepSamples: false)
    ctx.metric("scrollhover.\(name).frame_ms", samples: frames, keepSamples: false)
    ctx.metric("scrollhover.\(name).hitches_per_s", Double(hitches) / max(0.001, to - from), unit: "count")
    ctx.metric("scrollhover.\(name).under_changes", Double(hoverChanges), unit: "count")
    ctx.log("\(name): \(eventMs.count) events, \(frames.count) frames, \(hitches) hitches, refresh \(refresh) ms, \(hoverChanges) changes under the pointer")
  }
}
