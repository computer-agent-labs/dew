#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The page's own size is its card's inside: a page shows in its card 1 pt inside the card's outline
/// (`PaneCard`, `ShellGeometry.cardOutlineInset`), so its view, the engine's content in it and the viewport the page lays
/// out at (`innerWidth` × `innerHeight`) are the shell geometry's content rect less that inset on every side, in every
/// layout: the sidebar docked, hidden or floating, focus mode, split screen (both cards) and full screen. Measure saw the
/// AppKit twin's pages 3 px taller than today's at the same window (1385×940 against 1385×937, a test Mac, CEF 158).
extension UISuites {
  func addPageViewportTests(_ s: E2ESuite) {
    s.test("page viewport: the page is laid out at its card's inner size with the sidebar docked, hidden or floating, in focus mode and in split screen",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let rig = try await PageViewportRig.make(ctx)
      for mode in PageViewportRig.Mode.windowed { try await rig.check(mode) }
      // Again at the sweeps' 1200 × 760 window (the captures' size), where the screen has room for it.
      let w = rig.w
      let frame = w.frame
      ctx.onCleanup { w.setFrame(frame, display: true) }
      let visible = try ctx.unwrap(w.screen ?? NSScreen.main, "a screen").visibleFrame
      let sweep = NSRect(x: visible.minX, y: visible.maxY - 760, width: 1200, height: 760)
      guard visible.width >= sweep.width, visible.height >= sweep.height else {
        ctx.log("1200x760: the screen's visible frame \(NSStringFromRect(visible)) is smaller: not run")
        return
      }
      w.setFrame(sweep, display: true)
      try await ctx.waitUntil("the window is 1200x760", timeout: 3) { w.frame.size == sweep.size }
      for mode in PageViewportRig.Mode.windowed { try await rig.check(mode, window: "1200x760") }
    }

    s.test("page viewport: in full screen, with the top bar and edge to edge in focus mode, the page is laid out at its card's inner size",
           timeout: 90, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let rig = try await PageViewportRig.make(ctx)
      let w = rig.w
      ctx.onCleanup { if w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil); await ctx.sleep(1.5) } }
      if !w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
      try await ctx.waitUntil("in full screen", timeout: 8) { w.styleMask.contains(.fullScreen) && rig.app.isFullScreen }
      await ctx.sleep(1.0)
      for mode in [PageViewportRig.Mode.docked, .focus] { try await rig.check(mode, fullScreen: true) }
    }
  }
}

/// A workspace with a quiet page in the main pane and another as the side page, and the checks of their sizes.
@MainActor struct PageViewportRig {
  enum Mode: String {
    case docked = "sidebar docked", hidden = "sidebar hidden", floating = "sidebar floating", focus = "focus mode",
         split = "split screen"
    static let windowed: [Mode] = [.docked, .hidden, .floating, .focus, .split]
  }

  let ctx: E2EContext
  let w: NSWindow
  let app: AppState
  let main: BrowserTab
  let side: BrowserTab

  static func make(_ ctx: E2EContext) async throws -> PageViewportRig {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    if app.layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
    let restore = LagLayout.dock(app)
    ctx.onCleanup {
      app.effects.setSplitScreen(open: false)
      restore()
    }
    let t = try await ctx.workspace(d, "Page viewport", tree: [("main", [])])
    let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
    let main = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: t["main"]), "main id")), "main page")
    try await ctx.clickRow(d, w, t["main"])
    _ = try await ctx.readyBrowser(d, w, t["main"])
    let side = try ctx.unwrap(app.actions.createTab(in: ws, url: try ctx.fixture("/tab", ["n": "side"]), switchToTab: true,
                                                    displayInSideView: true), "side page")
    app.effects.setSplitScreen(open: true)
    try await ctx.waitUntil("the side page shows", timeout: 15) {
      guard let b = app.runtime.browser(for: side) else { return false }
      return b.view.window === w && !b.state.isLoading
    }
    app.effects.setSplitScreen(open: false)
    let content = try ctx.unwrap(w.contentView, "content view")
    ctx.log("window \(NSStringFromRect(w.frame)) content \(Int(content.bounds.width))x\(Int(content.bounds.height)) "
            + "contentRect \(NSStringFromSize(w.contentRect(forFrameRect: w.frame).size)) "
            + "screen \(NSStringFromRect(w.screen?.frame ?? .zero)) visible \(NSStringFromRect(w.screen?.visibleFrame ?? .zero)) "
            + "safe top \(w.screen?.safeAreaInsets.top ?? 0) scale \(w.backingScaleFactor) corner \(app.layout.windowCornerRadius) "
            + "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
    return PageViewportRig(ctx: ctx, w: w, app: app, main: main, side: side)
  }

  /// Puts the shell in `mode` (from the docked sidebar, no focus mode, no split).
  private func enter(_ mode: Mode) {
    if app.rightPanel.isShowingOrOpening, mode != .split { app.effects.setSplitScreen(open: false) }
    if app.focus.focusMode, mode != .focus { app.setFocusMode(false) }
    switch mode {
    case .docked, .split: if !app.layout.showLeftPanel || app.layout.leftPanelFloatingEnabled { app.setLeftPanel(showing: true, floating: false) }
    case .hidden: app.setLeftPanel(showing: false, floating: false)
    case .floating: app.setLeftPanel(showing: false, floating: true)
    case .focus: app.setLeftPanel(showing: true, floating: false)
    }
    if mode == .focus, !app.focus.focusMode { app.setFocusMode(true) }
    if mode == .split, !app.rightPanel.isShowingOrOpening { app.effects.setSplitScreen(open: true) }
  }

  /// What the shell geometry says the page's view is, in the window (AppKit's coordinates), and what it is.
  struct Reading: CustomStringConvertible {
    var wanted: CGRect
    var card: CGRect
    var view: CGRect
    var wantedCard: CGRect
    var engine: CGSize?
    var viewport: CGSize?
    /// The window's content height: the strips above and below the page (`description`).
    var windowHeight: CGFloat = 0
    var description: String {
      String(format: "top strip %.1f, bottom strip %.1f (wanted %.1f, %.1f); ", windowHeight - view.maxY, view.minY,
             windowHeight - wanted.maxY, wanted.minY) + "page view \(NSStringFromRect(view)) wanted \(NSStringFromRect(wanted)); card \(NSStringFromRect(card)) wanted "
        + "\(NSStringFromRect(wantedCard)); engine content \(engine.map { NSStringFromSize($0) } ?? "-"); "
        + "viewport \(viewport.map { "\(Int($0.width))x\(Int($0.height))" } ?? "-")"
    }
    /// The page's view and its card where the geometry puts them, and the page laid out at that size (CSS px, whole).
    var fits: Bool {
      Self.near(view, wanted) && Self.near(card, wantedCard) && (engine.map { abs($0.width - view.width) < 0.5 && abs($0.height - view.height) < 0.5 } ?? false)
        && (viewport.map { abs($0.width - wanted.width) < 1 && abs($0.height - wanted.height) < 1 } ?? false)
    }
    static func near(_ a: CGRect, _ b: CGRect) -> Bool {
      abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5 && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
    }
  }

  private func read(_ tab: BrowserTab, side: Bool) async -> Reading? {
    guard let b = app.runtime.browser(for: tab), b.view.window === w, let content = w.contentView else { return nil }
    let geo = ShellGeometry(.shell(of: app, windowSize: content.bounds.size))
    guard let pageRect = side ? geo.sideContent : geo.mainContent, let cardRect = side ? geo.sideCard : geo.mainCard else { return nil }
    let inset: CGFloat = geo.cornerRadius > 0 ? ShellGeometry.cardOutlineInset : 0
    // The geometry is top-down; the content view is flipped in today's app (its SwiftUI host) and not in the twin (its
    // AppKit root), and `convert` turns either into the window's bottom-up coordinates.
    @MainActor func inWindow(_ r: CGRect) -> CGRect {
      let local = content.isFlipped ? r : CGRect(x: r.minX, y: content.bounds.height - r.maxY, width: r.width, height: r.height)
      return content.convert(local, to: nil)
    }
    let view = b.view.convert(b.view.bounds, to: nil)
    let card = b.view.superview.map { $0.convert($0.bounds, to: nil) } ?? .zero
    let size = try? await ctx.js(b, "[innerWidth, innerHeight].join('x')")
    let wh = (size?.string ?? "").split(separator: "x").compactMap { Double($0) }
    return Reading(wanted: inWindow(pageRect.insetBy(dx: inset, dy: inset)), card: card,
                   view: view, wantedCard: inWindow(cardRect.insetBy(dx: inset, dy: inset)),
                   engine: b.view.subviews.first?.frame.size,
                   viewport: wh.count == 2 ? CGSize(width: wh[0], height: wh[1]) : nil,
                   windowHeight: content.convert(content.bounds, to: nil).maxY)
  }

  /// In `mode`, once the shell is at rest: each shown page (the side one in split screen) is its card's inner size.
  func check(_ mode: Mode, fullScreen: Bool = false, window: String? = nil) async throws {
    let label = (window.map { "\($0), " } ?? "") + (fullScreen ? "full screen, \(mode.rawValue)" : mode.rawValue)
    enter(mode)
    let pages: [(String, BrowserTab, Bool)] = mode == .split ? [("main", main, false), ("side", side, true)] : [("main", main, false)]
    try await ctx.waitUntil("\(label): the layout is in", timeout: 5) {
      (mode != .split || app.runtime.browser(for: side)?.view.window === w) && (mode != .focus || app.focus.focusMode)
    }
    // Past the motion (fastSnap, focus mode's ~0.65 s spring) and the page container's settle pass (0.4 s after it).
    await ctx.sleep(1.2)
    for (name, tab, isSide) in pages {
      var last: Reading?
      _ = await ctx.poll(timeout: 4, interval: 0.1) {
        last = await read(tab, side: isSide)
        return last?.fits == true
      }
      let reading = try ctx.unwrap(last, "\(label): the \(name) page in the window")
      ctx.log("\(label), \(name): \(reading)")
      ctx.expect(Reading.near(reading.card, reading.wantedCard), "\(label): the \(name) page's card is where the geometry puts it", "\(reading)")
      ctx.expect(Reading.near(reading.view, reading.wanted), "\(label): the \(name) page's view is its card's inner size", "\(reading)")
      ctx.expect(reading.engine.map { abs($0.width - reading.view.width) < 0.5 && abs($0.height - reading.view.height) < 0.5 } == true,
                 "\(label): the engine's content in the \(name) page is the page's size", "\(reading)")
      ctx.expect(reading.viewport.map { abs($0.width - reading.wanted.width) < 1 && abs($0.height - reading.wanted.height) < 1 } == true,
                 "\(label): the \(name) page is laid out at its card's inner size (innerWidth × innerHeight)", "\(reading)")
      if let v = reading.viewport {
        ctx.metric("page_viewport.\(window.map { "w\($0)_" } ?? "")\(fullScreen ? "fullscreen_" : "")\(mode.rawValue.replacingOccurrences(of: " ", with: "_")).\(name)_h", v.height, unit: "pt")
      }
    }
  }
}
