#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import Darwin

private final class Log {
  var lines: [String] = []; var worstGapOff: CGFloat = 0; var sideWidths = Set<Int>()
  var mainWidth: CGFloat?; var mainResizes = 0; var mainSettles = 0
  /// At each activity: the main card's right edge, whether the side page is in the window, and whether the side card
  /// is (its view in its host).
  var edges: [(edge: CGFloat, sideIn: Bool, cardIn: Bool)] = []
}

/// What the run loop's commits held after a docked popup's ‹ Back (the Back rounds' observer).
private final class BackRunLoopCommits { var boxWithoutPage = 0, noBoxNoList = 0; var noBoxNoListAt: String? }

/// ⌘→ (`toggleRightPanel`, the split screen / right sidebar): the main card's top bar and page once slid under the
/// right panel while it opened (the panel appeared at its end place and faded in over them, glass or a side page) and
/// while it closed (it faded out in place as the main card grew under it). The panel slides beside the main card: its
/// left edge on the main card's right edge plus the handle's gutter on every frame, moved, never resized
/// (`ShellGeometry.Input.rightPanelCardWidth`, `RightPanelState.contentWidth`).
///
/// The main page is red (`theme/red.html`: a red band at its top, `theme-color` red, so its card's toolbar band is red
/// too), the side page blue; light mode. Opened and closed with a side page, then with the glass side view (no side page).
/// On every frame the window server shows (a screen recording without `--in-process-gpu`, the page as people see it;
/// window captures with it), along the toolbar band's row:
/// - no red seen through the panel: past the main card's own red, no tinted red (red under glass or a part-transparent
///   card) wider than its edge's antialiasing;
/// - with a side page, its blue starts where it starts at rest from the main card's red (the gutter), within 1.5 pt.
/// At every run-loop activity, with a side page: its view's left edge stays where it is at rest from the main page's
/// right edge, within 1 pt. Per toggle: the main page resized once (`ShellPerfCounters.pageResizes`), the side page not
/// at all. The main thread's CPU time over each toggle is logged (for before/after; not checked).
extension UISuites {
  func addRightPanelClipTests(_ s: E2ESuite) {
    s.test("right panel: cmd-right opening and closing, the side card slides beside the main card, never over it", timeout: 120,
           requires: [.shellDriver, .foreground, .fixtures, .realEngine, .captures]) { ctx in
      let recording = !ctx.runner.options.inProcessGPU
      if recording ? !E2EWindowStream.isAvailable : !E2ECapture.isAvailable {
        try ctx.skip(recording ? "no Screen Recording permission (needed without --in-process-gpu)" : "window capture unavailable")
      }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let scheme = app.colorScheme
      app.colorScheme = .light
      let countersWere = ShellPerfCounters.enabled
      ShellPerfCounters.enabled = true
      let sideViewWas = app.rightPanel.sideViewType  // saved: the glass cases set it
      defer {
        ShellPerfCounters.enabled = countersWere
        if app.rightPanel.isShowingOrOpening { app.toggleSplitScreen() }
        app.rightPanel.sideViewType = sideViewWas
        app.colorScheme = scheme
      }
      if app.rightPanel.isShowingOrOpening {
        app.toggleSplitScreen()
        try await ctx.waitUntil("initial right panel closed", timeout: 3) {
          !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening
            && (w.contentView.flatMap(RightPanelFrames.sideCardHost(in:))?.phase ?? .hidden) == .hidden
        }
        try await self.windowAtRest(ctx, "initial right panel closed settled", in: w)
      }
      let t = try await ctx.workspace(d, "Slide", tree: [("m", []), ("s", [])],
                                      urls: [try ctx.fixture("/theme/red.html"), try ctx.fixture("/theme/blue.html")])
      try await ctx.clickRow(d, w, t["m"])
      try await ctx.waitUntil("main page displayed", timeout: 10) { ctx.isDisplayed(d, w, t["m"]) }
      let main = try ctx.unwrap(d.e2eBrowser(tabID: t["m"]), "main browser")
      let sideTab = try ctx.unwrap(app.library.workspaces.flatMap(\.tabs).first { $0.id.uuidString == t["s"] }, "side page")
      app.actions.toggleTabInSideView(sideTab)
      if !app.rightPanel.showing { app.effects.setSplitScreen(open: true) }
      let content = try ctx.unwrap(w.contentView, "content view")
      let sideHost = RightPanelFrames.sideCardHost(in: content)
      try await ctx.waitUntil("the side page shows", timeout: 10) {
        app.displayedSecondaryTab === sideTab && app.runtime.browser(for: sideTab)?.view.window === w
          && (sideHost?.phase ?? .shown) == .shown
      }
      try await self.windowAtRest(ctx, "initial side page settled", in: w)
      let mainContainer = try ctx.unwrap(main.view.superview, "main page container")
      @MainActor func windowFrame(_ v: NSView) -> NSRect { v.convert(v.bounds, to: nil) }
      @MainActor func sidePageView() -> NSView? { app.runtime.browser(for: sideTab)?.view }
      // The main card's band: the band view whose left edge is nearest the main page container's.
      var bands: [NSView] = []
      func walk(_ v: NSView) {
        if v is ToolbarBandFillView { bands.append(v) }
        for sub in v.subviews { walk(sub) }
      }
      walk(content)
      let band = try ctx.unwrap(bands.min { abs(windowFrame($0).minX - windowFrame(mainContainer).minX)
        < abs(windowFrame($1).minX - windowFrame(mainContainer).minX) }, "main band")
      // The band's row, under its controls (they'd hide its color); the gutter between the pages at rest, open.
      let bandRow = w.frame.height - windowFrame(band).minY - 4
      let restGap = try ctx.unwrap(sidePageView().map { windowFrame($0).minX - windowFrame(mainContainer).maxX }, "side page at rest")
      ctx.log(String(format: "at rest: main page %@, side page gap %.1f pt", NSStringFromRect(windowFrame(main.view)), restGap))

      typealias Row = RightPanelFrames.Row
      func scan(_ image: CGImage, row: CGFloat, scale: CGFloat) -> Row { RightPanelFrames.scan(image, row: row, scale: scale) }
      func text(_ r: ClosedRange<CGFloat>?) -> String { RightPanelFrames.text(r) }
      func mainThreadCPU() -> Double { RightPanelFrames.mainThreadCPU() }

      @MainActor func measure(_ what: String, sidePage: Bool) async throws {
        let log = Log()
        let t0 = ProcessInfo.processInfo.systemUptime
        var last = ""
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.allActivities.rawValue, true, 0) { _, _ in
          MainActor.assumeIsolated {
            let m = windowFrame(main.view), c = windowFrame(mainContainer)
            // A resize, or the sub-point refit as the spring settles (`BrowserContainerView.placePage`, as on main).
            if let width = log.mainWidth, abs(width - m.width) > 1 { log.mainResizes += 1 }
            else if let width = log.mainWidth, abs(width - m.width) > 0.01 { log.mainSettles += 1 }
            log.mainWidth = m.width
            log.edges.append((c.maxX, sidePageView()?.window != nil, E2EViewFrames.frame("rightPanel.sideCard", in: w) != nil))
            // Its view stays where it rests; the side card's host slides it (`SideCardHostView`): where it shows.
            let slide = sideHost?.shownTranslation ?? 0
            let side = sidePageView().flatMap { $0.window == nil ? nil : windowFrame($0).offsetBy(dx: slide, dy: 0) }
            if sidePage, let side {
              log.sideWidths.insert(Int(side.width.rounded()))
              // The main page is held larger while its card moves (the card clips it): the gutter is from the card's edge.
              let gap = side.minX - c.maxX
              log.worstGapOff = max(log.worstGapOff, abs(gap - restGap))
            }
            var containers: [String] = []
            @MainActor func find(_ v: NSView) {
              if v is BrowserContainerView, v !== mainContainer {
                let f = windowFrame(v)
                containers.append(String(format: "%.0f…%.0f%@", f.minX, f.maxX, v.subviews.isEmpty ? " empty" : ""))
              }
              for sub in v.subviews { find(sub) }
            }
            find(content)
            let line = String(format: "main card %.1f…%.1f page width %.1f | side page %@ | panel %@ | content %.0f | side shown %@, browser %@, containers %@",
                              c.minX, c.maxX, m.width, side.map { String(format: "%.1f…%.1f", $0.minX, $0.maxX) } ?? "none",
                              app.rightPanel.showing ? "open" : "closed", app.rightPanel.contentWidth,
                              app.displayedSecondaryTab === sideTab ? "yes" : "no", app.runtime.browser(for: sideTab) == nil ? "none" : "made",
                              containers.joined(separator: ", "))
            guard line != last else { return }
            last = line
            log.lines.append(String(format: "%6.1fms ", (ProcessInfo.processInfo.systemUptime - t0) * 1000) + line)
          }
        }
        let stream = recording ? try await E2EWindowStream.start(w) : nil
        let sampler = recording ? nil : try ctx.unwrap(E2EScreenSampler(window: w, rect: content.bounds, keepsImages: true), "screen sampler")
        await ctx.sleep(0.15)   // real-time capture pre-roll so stream records pre-toggle frame
        ShellPerfCounters.reset()
        log.mainWidth = windowFrame(main.view).width
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        let cpu0 = mainThreadCPU()
        app.toggleSplitScreen()  // what ⌘→ runs (`toggleRightPanel`)
        await ctx.sleep(1.0)   // real-time capture recording window across full slide transition
        let cpu = mainThreadCPU() - cpu0
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
        let resizes = ShellPerfCounters.pageResizes
        let samples: [(time: TimeInterval, image: CGImage?, contentScale: CGFloat)] = if let stream {
          await stream.stop().map { ($0.time, $0.image, $0.contentScale) }
        } else {
          sampler?.stop().map { ($0.time, $0.image, 1) } ?? []
        }
        ctx.attach(Data(log.lines.joined(separator: "\n").utf8), name: "\(what)-views.txt", allowedWhenPrivate: true)
        var lines: [String] = []
        var frames = 0, moving = 0, worstTinted: CGFloat = 0, worstGap: CGFloat = 0, worstIndex = -1, kept = 0, missing = 0
        var previous: ClosedRange<CGFloat>?
        let rows = samples.map { sample in sample.image.map { scan($0, row: bandRow, scale: w.backingScaleFactor * sample.contentScale) } }
        // The gutter as it shows at rest, open: before a close, or once an open has settled.
        let opened = what.hasSuffix("closing") ? rows.compactMap { $0 }.first : rows.compactMap { $0 }.last
        let pixelGap = opened.flatMap { row in row.red.flatMap { red in row.blue.map { $0.lowerBound - red.upperBound } } }
        // Where the main card's edge is with the panel closed: after a close, or before an open.
        let closedEdge = (what.hasSuffix("closing") ? rows.compactMap { $0 }.last : rows.compactMap { $0 }.first)?.red?.upperBound
        for (i, sample) in samples.enumerated() {
          guard let image = sample.image, let row = rows[i] else { continue }
          let ms = (sample.time - t0) * 1000
          lines.append(String(format: "%6.1fms red %@ (tinted past it %.0f pt) | blue %@", ms, text(row.red), row.tintedPastRed, text(row.blue)))
          kept += 1
          if kept < 60, let png = E2ECapture.pngData(image) { ctx.attach(png, name: String(format: "%@-%02d-%.0fms.png", what, kept, ms)) }
          guard let red = row.red else { continue }
          frames += 1
          if let previous, previous != red { moving += 1 }
          previous = red
          var off = row.tintedPastRed
          // The main card short of its closed place, the side card's place beside it still inside the window: the side page
          // shows there (not gone ahead of its slide).
          if sidePage, row.blue == nil, let closedEdge, let pixelGap, red.upperBound < closedEdge - 1.5,
             red.upperBound + pixelGap < content.bounds.width - 1 { missing += 1 }
          if sidePage, let blue = row.blue, let pixelGap {
            let gapOff = abs((blue.lowerBound - red.upperBound) - pixelGap)
            worstGap = max(worstGap, gapOff)
            off = max(off, gapOff)
          }
          if off > max(worstTinted, worstGap - 0.001) { worstIndex = i }
          worstTinted = max(worstTinted, row.tintedPastRed)
        }
        ctx.attach(Data(lines.joined(separator: "\n").utf8), name: "\(what)-frames.txt", allowedWhenPrivate: true)
        ctx.log(String(format: "%@: gutter at rest %@ pt; %d frames (%d moving); tinted red past the main card's up to %.0f pt; side page gap off by up to %.1f pt on screen, %.1f pt in its view; main page resized %d times (and %d sub-point settles; all pages' frame size changes %d); side page widths %@; main thread %.0f ms CPU over the toggle (worst frame #%d)",
                       what, pixelGap.map { String(format: "%.0f", $0) } ?? "-", frames, moving, worstTinted, worstGap, log.worstGapOff, log.mainResizes, log.mainSettles, resizes,
                       log.sideWidths.sorted().map(String.init).joined(separator: ","), cpu, worstIndex))
        ctx.expect(moving >= 3, "\(what): frames recorded while the card moves", "\(moving) of \(frames)")
        ctx.expect(worstTinted <= 3, "\(what): nothing of the main card shows through the panel on any frame",
                   String(format: "%.0f pt of tinted red", worstTinted))
        if sidePage {
          ctx.expect(worstGap <= 1.5, "\(what): the side page starts at the gutter past the main card on every frame",
                     String(format: "off by %.1f pt", worstGap))
          ctx.expect(log.worstGapOff <= 1, "\(what): the side page's view keeps beside the main card at every run-loop activity",
                     String(format: "off by %.1f pt", log.worstGapOff))
          ctx.expect(missing == 0, "\(what): the side page shows on every frame until the main card has reached its closed place",
                     "\(missing) frames without it")
          let closedView = what.hasSuffix("closing") ? log.edges.last?.edge : log.edges.first?.edge
          let leftEarly = closedView.map { closed in log.edges.filter { $0.edge < closed - 1 && !$0.sideIn }.count } ?? 0
          ctx.expect(leftEarly == 0, "\(what): the side page stays in the window until the main card has reached its closed place",
                     "\(leftEarly) run-loop activities without it")
          ctx.expect(log.sideWidths.count <= 1, "\(what): the side page isn't resized", log.sideWidths.sorted().map(String.init).joined(separator: ","))
        }
        // The side card (a side page's, or the glass side view's) is there until the main card has reached its closed
        // place: it slides out, not gone at the close's start.
        let closedPlace = what.hasSuffix("closing") ? log.edges.last?.edge : log.edges.first?.edge
        let cardGone = closedPlace.map { closed in log.edges.filter { $0.edge < closed - 1 && !$0.cardIn }.count } ?? 0
        ctx.expect(cardGone == 0, "\(what): the side card is there until the main card has reached its closed place",
                   "\(cardGone) run-loop activities without it (side view \(app.rightPanel.sideViewType))")
        ctx.expect(log.mainResizes == 1, "\(what): the main page is resized once", "\(log.mainResizes) times (all pages' frame size changes: \(resizes))")
        // The side card has landed (what's drawn round it in the root shows: shadow, agents' glows, dims) or gone.
        if let sideHost {
          let opening = what.hasSuffix("opening")
          ctx.expect(sideHost.phase == (opening ? .shown : .hidden), "\(what): the side card has \(opening ? "landed" : "gone past the edge")",
                     "\(sideHost.phase)")
          ctx.expect(!opening || sideHost.shownTranslation < 0.5, "\(what): at rest at its place",
                     String(format: "translation %.1f", sideHost.shownTranslation))
        }
      }

      // A side page: close, then open.
      try await measure("page-closing", sidePage: true)
      try await self.windowAtRest(ctx, "after page-closing", in: w)
      try await measure("page-opening", sidePage: true)
      try await self.windowAtRest(ctx, "after page-opening", in: w)
      // ⌘→ twice quickly, the open reversing the close before the main card has moved: the side card ends at rest, and
      // its shown translation never gets near past the window's edge on the way.
      if let sideHost, let restSide = sidePageView().map(windowFrame) {
        let away = content.bounds.width - restSide.minX
        let edgeAtRest = windowFrame(mainContainer).maxX
        app.toggleSplitScreen()
        // Right as the close starts, before the main card's first move (tens of ms later).
        let started = ProcessInfo.processInfo.systemUptime
        _ = await ctx.poll(timeout: 1, interval: 0.001) { sideHost.phase == .leaving }
        let moved = windowFrame(mainContainer).maxX - edgeAtRest
        app.toggleSplitScreen()
        ctx.log(String(format: "⌘→ twice: reversed %.0f ms after the close, the main card moved %.1f pt by then, side card at %.1f pt",
                       (ProcessInfo.processInfo.systemUptime - started) * 1000, moved, sideHost.shownTranslation))
        var farthest: CGFloat = 0
        let until = ProcessInfo.processInfo.systemUptime + 0.8
        while ProcessInfo.processInfo.systemUptime < until {
          farthest = max(farthest, sideHost.shownTranslation)
          await ctx.sleep(0.004)   // 0.8 s motion-sampling window tracking peak translation during reversal
        }
        ctx.expect(sideHost.phase == .shown && sideHost.shownTranslation < 0.5, "⌘→ twice: the side card is back at rest", "\(sideHost.phase)")
        ctx.expect(farthest < away * 0.75, "⌘→ twice: the side card doesn't jump past the window's edge",
                   String(format: "%.0f pt at most (past the edge: %.0f)", farthest, away))
        try await self.windowAtRest(ctx, "after double cmd-right", in: w)
      }
      // The window resized with the panel closed (where the card rests moves; while it's away its host isn't given that),
      // then ⌘→: the side card opens at the new place, the side page beside the main card on every frame, sized once.
      if let sideHost {
        app.toggleSplitScreen()
        try await ctx.waitUntil("panel closed before resize", timeout: 3) { sideHost.phase == .hidden }
        try await self.windowAtRest(ctx, "panel closed before resize settled", in: w)
        let frameWas = w.frame
        defer { w.setFrame(frameWas, display: true) }
        let givenWas = sideHost.given.place?.card
        for step in 1...6 {
          var f = frameWas
          f.size.width -= CGFloat(step) * 20
          w.setFrame(f, display: true)
          await ctx.sleep(0.03)   // paced live-resize sequence while closed
        }
        try await self.windowAtRest(ctx, "resized closed window settled", in: w)
        ctx.log("resized closed: the hosted card's place \(sideHost.given.place?.card == givenWas ? "waited" : "was given") meanwhile")
        try await measure("resized-page-opening", sidePage: true)
        try await self.windowAtRest(ctx, "after resized-page-opening", in: w)
      }
      // No side page: ⌘→ shows the glass side view.
      app.actions.toggleTabInSideView(sideTab)
      try await ctx.waitUntil("side tab returned to main", timeout: 3) { !sideTab.displayInSideView }
      if app.rightPanel.isShowingOrOpening {
        app.toggleSplitScreen()
        try await ctx.waitUntil("panel closed before glass cases", timeout: 3) {
          !app.rightPanel.isShowingOrOpening && (sideHost?.phase ?? .hidden) == .hidden
        }
      }
      try await ctx.clickRow(d, w, t["m"])
      try await ctx.waitUntil("main page displayed before glass cases", timeout: 3) { ctx.isDisplayed(d, w, t["m"]) }
      try await self.windowAtRest(ctx, "glass cases setup settled", in: w)
      // The panel's side view left at "side page" with none to show (as a side page in another workspace leaves it): the
      // glass Home shows under that type, and slides out like any side card.
      app.rightPanel.sideViewType = .sideWebView
      try await measure("glass-opening", sidePage: false)
      try await self.windowAtRest(ctx, "after glass-opening", in: w)
      try await measure("glass-closing", sidePage: false)
      // Animations off (Preferences): ⌘→ shows and hides the side card at once, no slide.
      let animations = app.preferences.enableAnimations
      app.setBoolPreference(.enableAnimations, false)
      defer { app.setBoolPreference(.enableAnimations, animations) }
      try await ctx.waitUntil("animations off", timeout: 2) { !AnimationPolicy.app.enabled }
      for opening in [true, false] {
        app.toggleSplitScreen()
        try await ctx.waitUntil("⌘→ \(opening ? "opened" : "closed")", timeout: 2) {
          app.rightPanel.showing == opening && (sideHost.map { $0.phase == (opening ? .shown : .hidden) } ?? true)
        }
        try await self.windowAtRest(ctx, "animations-off \(opening ? "open" : "close") settled", in: w)
        if let sideHost {
          ctx.expect(sideHost.phase == (opening ? .shown : .hidden), "animations off: the side card is \(opening ? "there" : "gone") at once",
                     "\(sideHost.phase)")
          ctx.expect(!opening || sideHost.shownTranslation < 0.5, "animations off: no slide",
                     String(format: "translation %.1f", sideHost.shownTranslation))
        }
      }
    }
    // The side card's page is kept while it slides out (`AppState.sideCardSliding`). A slide-out turned back (⌘→ closing,
    // then opening again before it's gone) ends with the card shown and no "gone": a side page that left its workspace
    // meanwhile is let go then, not kept in the side pane until something else refreshes it. Driven through the flag
    // itself, as the side card's host sets it, so the card's own motion can't stand in for it.
    s.test("right panel: a slide-out turned back lets go of a side page that left its workspace while the card slid",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      if app.rightPanel.isShowingOrOpening {
        app.toggleSplitScreen()
        try await ctx.waitUntil("initial panel closed", timeout: 3) { !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening }
        try await self.windowAtRest(ctx, "initial panel closed settled", in: w)
      }
      ctx.onCleanup { if app.rightPanel.isShowingOrOpening { app.toggleSplitScreen() } }
      let t = try await ctx.workspace(d, "Turned back", tree: [("m", []), ("s", [])],
                                      urls: [try ctx.fixture("/theme/red.html"), try ctx.fixture("/theme/blue.html")])
      try await ctx.clickRow(d, w, t["m"])
      try await ctx.waitUntil("main page displayed", timeout: 10) { ctx.isDisplayed(d, w, t["m"]) }
      let workspace = try ctx.unwrap(app.currentWorkspace, "the workspace")
      let side = try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == t["s"] }, "side page")
      app.actions.toggleTabInSideView(side)
      if !app.rightPanel.showing { app.effects.setSplitScreen(open: true) }
      try await ctx.waitUntil("the side page shows", timeout: 10) {
        app.displayedSecondaryTab === side && !app.sideCardSlidingOut
          && (w.contentView.flatMap(RightPanelFrames.sideCardHost(in:))?.phase ?? .shown) == .shown
      }
      try await self.windowAtRest(ctx, "side card landed", in: w)
      try ctx.require(!app.sideCardSlidingOut, "no slide under way")

      // The card starts sliding out; the side page leaves the workspace meanwhile: kept while the card slides.
      app.sideCardSliding(out: true)
      ctx.onCleanup { if app.sideCardSlidingOut { app.sideCardSliding(out: false) } }
      workspace.secondaryTab = nil
      app.refreshDisplayedTabs(immediately: true)
      ctx.expect(app.displayedSecondaryTab === side, "kept while the card slides out")
      // Negative-assertion soak: verify delayed refreshes keep the side tab while the card is still sliding out.
      _ = await ctx.poll(timeout: 0.5) { app.displayedSecondaryTab !== side }
      ctx.expect(app.displayedSecondaryTab === side, "still kept, still sliding")

      // Turned back: the card is shown again, never gone past the edge.
      app.sideCardSliding(out: false)
      try await ctx.waitUntil("the side page let go", timeout: 2) { app.displayedSecondaryTab == nil }
    }

    // ⌘→ over and over: a close pressed soon after the side card has landed slides it out, and the next open
    // brings it back. Each round: open, wait for the main card at its open place and the side card landed, wait 35 to
    // 160 ms, close, and check the main card gets back to its closed place and the side card past the window's edge.
    // Then a person's rhythm: ⌘→ every 400 to 600 ms (some 80 to 150 ms, reversing a slide), 20 times with each
    // kind of view the side card draws (`AppState.toggleSplitScreen`), and the cheat sheet's C and Ask Dew's own open and
    // close the same way.
    s.test("right panel: cmd-right over and over, every close soon after the side card lands slides it out, and every press every half second with each kind of side view (C and Ask Dew's own too)",
           timeout: 300,
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let sideViewWas = app.rightPanel.sideViewType
      defer {
        if app.rightPanel.isShowingOrOpening { app.toggleSplitScreen() }
        app.rightPanel.sideViewType = sideViewWas
      }
      if app.rightPanel.isShowingOrOpening {
        app.toggleSplitScreen()
        try await ctx.waitUntil("initial panel closed", timeout: 3) { !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening }
        try await self.windowAtRest(ctx, "initial panel closed settled", in: w)
      }
      let t = try await ctx.workspace(d, "Over and over", tree: [("m", []), ("s", [])],
                                      urls: [try ctx.fixture("/theme/red.html"), try ctx.fixture("/theme/blue.html")])
      try await ctx.clickRow(d, w, t["m"])
      try await ctx.waitUntil("main page displayed", timeout: 10) { ctx.isDisplayed(d, w, t["m"]) }
      let main = try ctx.unwrap(d.e2eBrowser(tabID: t["m"]), "main browser")
      let mainContainer = try ctx.unwrap(main.view.superview, "main page container")
      let content = try ctx.unwrap(w.contentView, "content view")
      let sideHost = try ctx.unwrap(RightPanelFrames.sideCardHost(in: content), "the side card's host")
      app.rightPanel.sideViewType = .home
      try await self.windowAtRest(ctx, "initial home state settled", in: w)
      @MainActor func edge() -> CGFloat { mainContainer.convert(mainContainer.bounds, to: nil).maxX }
      @MainActor func poll(_ seconds: Double, _ done: () -> Bool) async -> Bool {
        await ctx.poll(timeout: seconds, interval: 0.004, done)
      }
      let closedPlace = edge()
      var missed: [String] = []
      for (round, delay) in [0.035, 0.05, 0.07, 0.09, 0.11, 0.13, 0.16, 0.04, 0.06, 0.08, 0.1, 0.12].enumerated() {
        app.toggleSplitScreen()
        var last = edge(), still = 0
        // The launch's first open also makes the side view and its first frames: a busy host took it past 1.5 s twice
        // (an open; the closes below keep their 1.5 s).
        let opened = await poll(round == 0 ? 6 : 1.5) {
          let now = edge()
          still = abs(now - last) < 0.25 && now < closedPlace - 50 ? still + 1 : 0
          last = now
          return still >= 3 && sideHost.phase == .shown
        }
        guard opened else {
          missed.append("round \(round): the open didn't land (main card at \(Int(last)), side card \(sideHost.phase))")
          break
        }
        await ctx.sleep(delay)   // post-landing delay schedule (35-160 ms) before closing
        app.toggleSplitScreen()
        let closed = await poll(1.5) { abs(edge() - closedPlace) < 1 && sideHost.phase == .hidden }
        if !closed {
          missed.append(String(format: "round %d: a close %.0f ms after landing left the main card at %.0f (closed: %.0f), the side card %@",
                               round, delay * 1000, edge(), closedPlace, "\(sideHost.phase)"))
          break
        }
        try await self.windowAtRest(ctx, "round \(round) closed settled", in: w)
      }
      ctx.expect(missed.isEmpty, "⌘→ over and over: every close soon after the side card lands slides it out, every open brings it back",
                 missed.joined(separator: "; "))
      guard missed.isEmpty else { return }
      // Every half second, with each kind of view the side card draws, some presses reversing a slide mid-way: each press
      // flips the panel's state, and by the next one the cards have left where they were (sliding toward the new state, or
      // there). Before the fix, on macOS 26, a close left the window open (the state closed, the main
      // card at its open place, the side card landed) with the cheat sheet and Ask Dew, whose views read the panel's
      // state from the side card's host: 13 to 19 presses of their 40 with ⌘→; with the cheat sheet's own key (C) 18 of
      // 40, with Ask Dew's own open and close 16 of 40. macOS 27 lost none. A docked extension popup's close also
      // rewrites the kind (to Extensions), so it's set again before each open. The side page goes last: with one in the
      // workspace, every open shows it.
      let sideTab = try ctx.unwrap(app.library.workspaces.flatMap(\.tabs).first { $0.id.uuidString == t["s"] }, "side page")
      // The 80 to 150 ms ones come while the slide (`.fastSnap`, about 200 ms) is under way: the next press reverses it.
      let intervals = [0.42, 0.5, 0.08, 0.58, 0.45, 0.12, 0.55, 0.4, 0.15, 0.6, 0.48, 0.1, 0.52, 0.44, 0.56, 0.09, 0.46, 0.54, 0.13, 0.43]
      var lost: [String] = [], presses = 0
      /// Presses `toggle` (given whether it opens) at the intervals, then closes the panel.
      @MainActor func rhythm(_ label: String, _ toggle: @MainActor (Bool) -> Void) async {
        for (press, interval) in intervals.enumerated() {
          let opening = !app.rightPanel.isShowingOrOpening, from = edge()
          toggle(opening)
          presses += 1
          let flipped = app.rightPanel.isShowingOrOpening == opening
          await ctx.sleep(interval)   // human toggle rhythm (80-600 ms, some reversing mid-slide)
          let phase = sideHost.phase
          // The side card on its way to the new state or there: its host moves only when the root has drawn the change (a
          // missed close leaves it landed). At rest, the main card where that state puts it. Moving, the main card may
          // not have started yet (a first showing of a heavy side view, a busy host, a reversal before the slide began).
          let toward = opening ? phase == .entering || phase == .shown : phase == .leaving || phase == .hidden
          let restAgrees = phase == .shown ? edge() < closedPlace - 50 : phase == .hidden ? abs(edge() - closedPlace) < 1 : true
          let followed = toward && restAgrees
          if !flipped || !followed {
            lost.append(String(format: "%@ press %d (%@, %.0f ms): state %@, side card %@, main card's edge %.0f (was %.0f)",
                               label, press, opening ? "open" : "close", interval * 1000, flipped ? "changed" : "unchanged",
                               "\(phase)", edge(), from))
          }
        }
        if app.rightPanel.isShowingOrOpening { app.toggleSplitScreen() }
        _ = await poll(1.5) { sideHost.phase == .hidden && abs(edge() - closedPlace) < 1 }
      }
      let kinds: [SideViewType] = [.home, .extensions, .modal(.extensionPopup(extensionID: "e2e-docked-popup")),
                                   .cheatSheet, .downloadManager, .assistant, .sideWebView]
      for kind in kinds {
        if kind == .sideWebView {
          app.actions.toggleTabInSideView(sideTab)
          _ = await poll(3) { sideHost.phase == .shown }
        } else {
          app.rightPanel.sideViewType = kind
        }
        try await self.windowAtRest(ctx, "kind \(kind.rawValue) settled", in: w)
        await rhythm("⌘→ \(kind.rawValue)") { opening in
          if opening, kind != .sideWebView { app.rightPanel.sideViewType = kind }
          app.toggleSplitScreen()
        }
        // Back out of the side view, the red page staying the main one (a person's toggle would show this one there).
        if kind == .sideWebView {
          app.actions.toggleTabInSideView(sideTab, userInitiated: false)
          app.currentWorkspace?.liveState.focusedOn = .primary
        }
      }
      // The cheat sheet's own key (C: `toggleSideView`) and Ask Dew's own open and close, the same way.
      await rhythm("C") { _ in app.toggleSideView(.cheatSheet) }
      // (Ask Dew in a build with Dew Agent: `E2EDew.showAskDew`.)
      if let askDew = E2EDew.showAskDew {
        await rhythm("Ask Dew") { opening in askDew(app, opening) }
        // The Tips tour's close of Dew Agent (`HintSystem.closeDewAgentPanel`, what its "Start browsing" runs), the same way,
        // with Ask Dew in the side card. In an animated transaction, on macOS 26, main lost 7 of 30 closes called this way.
        let hints = try ctx.unwrap(app.hints, "the hint system")
        await rhythm("Tips close") { opening in
          if opening { askDew(app, true) } else { hints.closeDewAgentPanel(in: app) }
        }
      }
      app.rightPanel.sideViewType = .home
      if app.rightPanel.isShowingOrOpening { app.toggleSplitScreen() }
      _ = await poll(1.5) { sideHost.phase == .hidden }
      ctx.log("every half second: \(lost.count) of \(presses) presses left the window as it was")
      ctx.expect(lost.isEmpty, "⌘→, C, Ask Dew and the Tips close every half second, with each kind of side view: every press moves the window",
                 lost.joined(separator: "; "))
      guard lost.isEmpty else { return }
      // The card rests at the panel's open width: a divider drag (which sets the width, `ShellChrome`) moves it with the
      // main card, and a window resized while it's closed opens it at the new place. Read on a side page's view (where
      // the card lays it out; the slide is on its layer).
      @MainActor func sidePage() -> NSRect? {
        app.runtime.browser(for: sideTab)?.view.window === w ? app.runtime.browser(for: sideTab).map { $0.view.convert($0.view.bounds, to: nil) } : nil
      }
      @MainActor func landed() async -> Bool { await poll(3) { sideHost.phase == .shown && sidePage() != nil } }
      app.actions.toggleTabInSideView(sideTab)
      if !app.rightPanel.showing { app.effects.setSplitScreen(open: true) }
      guard await landed(), let rest = sidePage() else { ctx.expect(false, "the side page lands", "\(sideHost.phase)"); return }
      try await self.windowAtRest(ctx, "side page landed settled", in: w)
      let gap = rest.minX - edge(), widthWas = app.rightPanel.width, frameWas = w.frame
      defer {
        if app.rightPanel.isShowingOrOpening { app.rightPanel.width = widthWas }
        w.setFrame(frameWas, display: true)
      }
      app.rightPanel.width = widthWas - 80
      _ = await ctx.poll(timeout: 2) { sidePage().map { abs($0.minX - (rest.minX + 80)) < 1 } ?? false }
      try await self.windowAtRest(ctx, "divider drag narrower settled", in: w)
      let dragged = sidePage()
      ctx.expect(dragged.map { abs($0.minX - edge() - gap) < 1 && abs($0.minX - (rest.minX + 80)) < 1 } ?? false,
                 "a divider drag moves the side card with the main card",
                 "side page at \(dragged.map { "\($0.minX)" } ?? "-") (was \(rest.minX)), main card's edge \(edge()), gap \(gap)")
      app.rightPanel.width = widthWas
      _ = await ctx.poll(timeout: 2) { sidePage().map { abs($0.minX - rest.minX) < 1 } ?? false }
      try await self.windowAtRest(ctx, "divider drag restored settled", in: w)
      app.toggleSplitScreen()
      _ = await poll(1.5) { sideHost.phase == .hidden }
      try await self.windowAtRest(ctx, "panel closed before window resize", in: w)
      var narrower = frameWas
      narrower.size.width -= 160
      w.setFrame(narrower, display: true)
      try await self.windowAtRest(ctx, "narrower window settled", in: w)
      app.toggleSplitScreen()
      let reopened = await landed() ? sidePage() : nil
      ctx.expect(reopened.map { abs($0.minX - edge() - gap) < 1 && $0.maxX <= content.bounds.width } ?? false,
                 "opened after the window was resized closed, the side card rests at its new place",
                 "side page at \(reopened.map { "\($0.minX)…\($0.maxX)" } ?? "-") in \(content.bounds.width), main card's edge \(edge()), gap \(gap)")
    }
    // Closing, the card keeps what it showed as the close began. ⌘→ over a docked extension popup makes the panel
    // Extensions for next time; the card slides out as
    // the popup, its page in its box, at every pass of the slide (it was an empty box, then the manager). A test of its
    // own: the probe extension needs the real engine, which the rhythm above doesn't.
    // The divider dragged across the minimum: under it the panel springs shut at once, mid-drag;
    // back over it (or dragged out from the shut panel) it springs open to the pointer's width, then follows it; letting
    // go changes nothing more. Plain writes the root springs (`RightPanelState.dividerCrossed`, rule 12), checked as the
    // half-second test checks ⌘→: after each crossing, held still for a while (some short enough that the next crossing
    // turns the spring round), the state flipped, the side card on its way or there, and there, the main card at rest
    // where the state puts it (the spring settles within 0.3 s). Real drags of the handle: a press in an inactive window
    // only brings it forward (the handle takes no first mouse), so the app is in front.
    s.test("right panel: the divider dragged across the minimum, real drags: under it the panel springs shut mid-drag, back over it springs open to the pointer, and a drag from the shut panel springs it open",
           timeout: 300, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let sideViewWas = app.rightPanel.sideViewType, widthWas = app.rightPanel.savedWidth
      defer {
        if app.rightPanel.isShowingOrOpening { app.toggleSplitScreen() }
        app.rightPanel.sideViewType = sideViewWas
      }
      if app.rightPanel.isShowingOrOpening {
        app.toggleSplitScreen()
        try await ctx.waitUntil("initial panel closed", timeout: 3) { !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening }
        try await self.windowAtRest(ctx, "initial panel closed settled", in: w)
      }
      let t = try await ctx.workspace(d, "Divider crossing", tree: [("m", [])], urls: [try ctx.fixture("/theme/red.html")])
      try await ctx.clickRow(d, w, t["m"])
      try await ctx.waitUntil("main page displayed", timeout: 10) { ctx.isDisplayed(d, w, t["m"]) }
      let main = try ctx.unwrap(d.e2eBrowser(tabID: t["m"]), "main browser")
      let mainContainer = try ctx.unwrap(main.view.superview, "main page container")
      let content = try ctx.unwrap(w.contentView, "content view")
      let sideHost = try ctx.unwrap(RightPanelFrames.sideCardHost(in: content), "the side card's host")
      try await self.windowAtRest(ctx, "initial divider window settled", in: w)
      @MainActor func edge() -> CGFloat { mainContainer.convert(mainContainer.bounds, to: nil).maxX }
      @MainActor func poll(_ seconds: Double, _ done: () -> Bool) async -> Bool {
        await ctx.poll(timeout: seconds, interval: 0.004, done)
      }
      let closedPlace = edge()
      @MainActor func open(_ kind: SideViewType) async -> Bool {
        app.rightPanel.sideViewType = kind
        if !app.rightPanel.isShowingOrOpening { app.toggleSplitScreen() }
        guard await poll(4, { sideHost.phase == .shown && edge() < closedPlace - 50 }) else { return false }
        _ = await ctx.poll(timeout: 3) { w.contentView.map { Self.layersAtRest(in: $0) } ?? true }
        return true
      }
      guard await open(.cheatSheet) else { ctx.expect(false, "the panel opens", "side card \(sideHost.phase)"); return }
      // Open at a width, the main card's edge is this much further in than the width (the gutter, the margin).
      let inset = closedPlace - edge() - app.rightPanel.width
      var lost: [String] = [], crossings = 0
      /// A crossing just made, `label`: held still `interval`, then where it should be (open: at the drag's width).
      @MainActor func check(_ label: String, opening: Bool, interval: Double) async {
        crossings += 1
        // The drag's last events are posted: the app handles them on its next turns.
        let flipped = await poll(0.15) { app.rightPanel.showing == opening }
        await ctx.sleep(interval)   // crossing hold schedule (80-550 ms, some reversing mid-spring)
        let phase = sideHost.phase
        let toward = opening ? phase == .entering || phase == .shown : phase == .leaving || phase == .hidden
        var rest = true
        if opening, phase == .shown {
          rest = await poll(0.3) { abs(edge() - (closedPlace - inset - app.rightPanel.width)) < 1 }
        } else if !opening, phase == .hidden {
          rest = await poll(0.3) { abs(edge() - closedPlace) < 1 }
        }
        if !flipped || !toward || !rest {
          lost.append(String(format: "%@ (%@, held %.0f ms): state %@, side card %@, main card's edge %.0f (%@ %.0f)",
                             label, opening ? "open" : "close", interval * 1000, flipped ? "changed" : "unchanged", "\(phase)",
                             edge(), opening ? "at the pointer" : "closed", opening ? closedPlace - inset - app.rightPanel.width : closedPlace))
        }
      }
      // Some held long enough for the spring to settle, some short enough to turn it round.
      let intervals = [0.42, 0.08, 0.5, 0.12, 0.45, 0.15, 0.55, 0.1, 0.48, 0.09, 0.4, 0.13]
      var i = 0
      @MainActor func next() -> Double { defer { i += 1 }; return intervals[i % intervals.count] }
      for kind in [SideViewType.cheatSheet, .assistant] {
        for round in 0..<6 {
          guard await open(kind) else { lost.append("\(kind.rawValue) \(round): didn't open"); continue }
          let a = mainContainer.convert(mainContainer.bounds, to: nil)
          let press = NSPoint(x: (a.maxX + 4).rounded(), y: a.midY.rounded()), from = app.rightPanel.width
          @MainActor func at(_ target: CGFloat) -> NSPoint { NSPoint(x: press.x + (from - target), y: press.y) }
          let gesture = await E2EDragGesture.begin(at: press, in: w, hold: 0.05)
          await gesture.move(to: at(from - 60), duration: 0.1, hz: 60)
          await gesture.move(to: at(120), duration: 0.15, hz: 60)
          await check("\(kind.rawValue) \(round), under", opening: false, interval: next())
          await gesture.move(to: at(260), duration: 0.15, hz: 60)
          await check("\(kind.rawValue) \(round), back over", opening: true, interval: next())
          // Every other round, under again and let go there; else let go open. Either way the let go changes nothing.
          let shut = round % 2 == 0
          if shut {
            await gesture.move(to: at(100), duration: 0.12, hz: 60)
            await check("\(kind.rawValue) \(round), under again", opening: false, interval: next())
          }
          await gesture.release(hold: 0)
          _ = await poll(1.5) {
            shut ? !app.rightPanel.showing && sideHost.phase == .hidden && abs(edge() - closedPlace) < 1
              : app.rightPanel.showing && sideHost.phase == .shown && abs(edge() - (closedPlace - inset - app.rightPanel.width)) < 1
          }
          try await self.windowAtRest(ctx, "\(kind.rawValue) \(round) after release", in: w)
          let stayed = shut ? !app.rightPanel.showing && sideHost.phase == .hidden && abs(edge() - closedPlace) < 1
            : app.rightPanel.showing && sideHost.phase == .shown && abs(edge() - (closedPlace - inset - app.rightPanel.width)) < 1
          if !stayed {
            lost.append(String(format: "%@ %d, let go %@: state %@, side card %@, main card's edge %.0f", kind.rawValue, round,
                               shut ? "shut" : "open", app.rightPanel.showing ? "open" : "shut", "\(sideHost.phase)", edge()))
          }
          // From the shut panel: pressed in the gutter at the window's edge and dragged out to 300 pt.
          if shut, !app.rightPanel.isShowingOrOpening {
            let p = NSPoint(x: (closedPlace + 4).rounded(), y: a.midY.rounded())
            let fromShut = await E2EDragGesture.begin(at: p, in: w, hold: 0.05)
            await fromShut.move(to: NSPoint(x: p.x - 300, y: p.y), duration: 0.25, hz: 60)
            await check("\(kind.rawValue) \(round), from shut", opening: true, interval: next())
            await fromShut.release(hold: 0)
          }
        }
      }
      ctx.log("divider crossings: \(lost.count) of \(crossings) left the window as it was")
      ctx.expect(lost.isEmpty, "every crossing of the minimum springs the panel shut or open, and the let go changes nothing more",
                 lost.joined(separator: "; "))
      // The width chosen before, back (set while open: a width set on a shut panel opens it), then shut.
      if !app.rightPanel.showing { _ = await open(.home) }
      if app.rightPanel.showing { app.rightPanel.width = widthWas }
      if app.rightPanel.isShowingOrOpening { app.toggleSplitScreen() }
      _ = await poll(1.5) { sideHost.phase == .hidden }
    }

    s.test("right panel: cmd-right over a docked extension popup, the card slides out as the popup, its page in it",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let sideViewWas = app.rightPanel.sideViewType
      defer {
        if app.rightPanel.isShowingOrOpening { app.toggleSplitScreen() }
        app.rightPanel.sideViewType = sideViewWas
      }
      if app.rightPanel.isShowingOrOpening {
        app.toggleSplitScreen()
        try await ctx.waitUntil("initial panel closed", timeout: 3) { !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening }
        try await self.windowAtRest(ctx, "initial panel closed settled", in: w)
      }
      let t = try await ctx.workspace(d, "Docked popup", tree: [("m", [])], urls: [try ctx.fixture("/extension/page.html")])
      try await ctx.clickRow(d, w, t["m"])
      try await ctx.waitUntil("main page displayed", timeout: 10) { ctx.isDisplayed(d, w, t["m"]) }
      let content = try ctx.unwrap(w.contentView, "content view")
      let sideHost = try ctx.unwrap(RightPanelFrames.sideCardHost(in: content), "the side card's host")
      @MainActor func poll(_ seconds: Double, _ done: () -> Bool) async -> Bool {
        await ctx.poll(timeout: seconds, interval: 0.004, done)
      }
      let extensions = try ctx.unwrap(app.extensions, "extensions")
      let probe = try await ctx.probeExtension()
      try await ctx.waitUntil("Dew lists the probe", timeout: 10) { extensions.model.info(probe.id) != nil }
      var popupChanged: [String] = []
      for round in 1...3 {
        extensions.togglePopup(probe.id)
        try await ctx.waitUntil("the probe's popup open (round \(round))", timeout: 10) { extensions.popup?.handle != nil }
        extensions.movePopup(to: .side)
        let page = try ctx.unwrap(extensions.popup?.handle?.view, "the popup's page")
        let docked = await poll(8) {
          extensions.sidePopupExtensionID == probe.id && sideHost.phase == .shown && page.window === w
            && E2EViewFrames.frame("extension.side.page", in: w) != nil
        }
        guard docked else { ctx.expect(false, "the probe's popup docks (round \(round))", "\(sideHost.phase)"); break }
        try await self.windowAtRest(ctx, "docked popup settled (round \(round))", in: w)
        app.toggleSplitScreen()  // what ⌘→ runs
        var leavingPasses = 0
        _ = await poll(2.0) {
          if sideHost.phase == .hidden { return true }
          if sideHost.phase == .leaving {
            leavingPasses += 1
            if page.window !== w || E2EViewFrames.frame("extension.side.page", in: w) == nil {
              popupChanged.append(String(format: "round %d: %@ at pass %d of the slide", round,
                                         page.window === w ? "the popup's box gone" : "its page out of the window", leavingPasses))
              return true
            }
          }
          return false
        }
        if extensions.popup != nil { extensions.closePopup() }
        _ = await poll(1.5) { sideHost.phase == .hidden }
        try await self.windowAtRest(ctx, "after popup slide-out (round \(round))", in: w)
      }
      ctx.expect(popupChanged.isEmpty, "⌘→ over a docked popup: the card slides out as the popup, its page in it",
                 popupChanged.joined(separator: "; "))
      // The popup's own ‹ Back (`closePopup(returnToManager:)`, what the button runs): straight to the Extensions list in
      // the open panel. At every pass the side card stays where it rests (main closed the panel and opened it again in
      // one turn: it went leaving, then entering). Right after each of the run loop's commits, the popup's box or the list
      // is there (the AppKit app's new side view committed at 0 pt had neither; so would a list that never comes), and the
      // box never without its page. These see only the run loop's commits, not Chromium's: main passes them, and that no
      // empty card reaches the screen is shown by screen captures, not here.
      var backFlaws: [String] = []
      let cappedBefore = SidePopupBackCloser.capped
      for round in 1...3 {
        extensions.togglePopup(probe.id)
        try await ctx.waitUntil("the probe's popup open (Back, round \(round))", timeout: 10) { extensions.popup?.handle != nil }
        extensions.movePopup(to: .side)
        let page = try ctx.unwrap(extensions.popup?.handle?.view, "the popup's page")
        let docked = await poll(8) {
          extensions.sidePopupExtensionID == probe.id && sideHost.phase == .shown && page.window === w
            && E2EViewFrames.frame("extension.side.page", in: w) != nil
        }
        guard docked else { backFlaws.append("round \(round): the popup didn't dock (\(sideHost.phase))"); break }
        try await self.windowAtRest(ctx, "docked popup settled (Back, round \(round))", in: w)
        // Read right after each of the run loop's Core Animation commits, not between turns, where a view made in this
        // turn's update but not yet laid out reads as missing.
        let committed = BackRunLoopCommits()
        let afterCommit = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 2_100_000) { _, _ in
          MainActor.assumeIsolated {
            let box = E2EViewFrames.frame("extension.side.page", in: w) != nil
            let list = E2EViewFrames.frame("extension.tile.\(probe.id)", in: w) != nil
            if box, page.window !== w { committed.boxWithoutPage += 1 }
            // The popup's box gone and the list not there yet (a slot at 0 pt, or no list).
            if !box, !list {
              committed.noBoxNoList += 1
              if committed.noBoxNoListAt == nil {
                committed.noBoxNoListAt = String(format: "kind %@, popup %@, the list's header %@, its page %@",
                                             app.rightPanel.sideViewType.rawValue, extensions.popup == nil ? "gone" : "there",
                                             E2EViewFrames.frame("extensions.add", in: w) == nil ? "absent" : "there",
                                             page.window === w ? "in the window" : "out")
              }
            }
          }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), afterCommit, .commonModes)
        extensions.closePopup(returnToManager: true)
        var passes = 0, moved: String?
        _ = await poll(1.0) {
          if sideHost.phase != .shown, moved == nil { moved = "\(sideHost.phase)" }
          let list = E2EViewFrames.frame("extension.tile.\(probe.id)", in: w) != nil
          if E2EViewFrames.frame("extension.side.page", in: w) == nil, list, page.window !== w { return true }
          passes += 1
          return false
        }
        try await self.windowAtRest(ctx, "after Back to Extensions list (round \(round))", in: w)
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), afterCommit, .commonModes)
        if committed.noBoxNoList > 0 {
          backFlaws.append("round \(round): neither the popup's box nor the list in \(committed.noBoxNoList) run-loop commits "
                           + "(\(committed.noBoxNoListAt ?? ""))")
        }
        if let moved { backFlaws.append("round \(round): the side card went \(moved)") }
        if committed.boxWithoutPage > 0 {
          backFlaws.append("round \(round): the popup's box without its page in \(committed.boxWithoutPage) run-loop commits")
        }
        if page.window != nil { backFlaws.append("round \(round): its page still in a window after \(passes) passes") }
        if app.rightPanel.sideViewType != .extensions || !app.rightPanel.showing {
          backFlaws.append("round \(round): the panel shows \(app.rightPanel.sideViewType.rawValue), \(app.rightPanel.showing ? "open" : "closed")")
        }
        app.toggleSplitScreen()
        _ = await poll(1.5) { sideHost.phase == .hidden }
        try await self.windowAtRest(ctx, "panel closed after Back (round \(round))", in: w)
      }
      // Its page closed once a frame with the list was shown, never by the 1 s cap (`SidePopupBackCloser`).
      if SidePopupBackCloser.capped != cappedBefore {
        backFlaws.append("the page closed by the 1 s cap \(SidePopupBackCloser.capped - cappedBefore) times, no frame with the list shown")
      }
      ctx.expect(backFlaws.isEmpty,
                 "‹ Back from a docked popup: the Extensions list in the open panel, the card staying, the box or the list in every run-loop commit",
                 backFlaws.joined(separator: "; "))
    }
    // ⌘← and focus mode over and over (the same hazard as ⌘→: the root, laid out inside the change, missed it). Each
    // round toggles, waits for the cards to settle, waits 35 to 160 ms, toggles back and checks the cards get back
    // where they were: the main card, and with a side page open its page too. With the panel closed, then with a side
    // page open.
    s.test("right panel: cmd-left and focus mode over and over, panel closed and a side page open, the cards follow every time",
           timeout: 150, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      defer {
        if app.focus.focusMode { app.setFocusMode(false) }
        if app.rightPanel.isShowingOrOpening { app.toggleSplitScreen() }
      }
      if app.rightPanel.isShowingOrOpening {
        app.toggleSplitScreen()
        try await ctx.waitUntil("initial panel closed", timeout: 3) { !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening }
        try await self.windowAtRest(ctx, "initial panel closed settled", in: w)
      }
      let t = try await ctx.workspace(d, "Shell over and over", tree: [("m", []), ("s", [])],
                                      urls: [try ctx.fixture("/theme/red.html"), try ctx.fixture("/theme/blue.html")])
      try await ctx.clickRow(d, w, t["m"])
      try await ctx.waitUntil("main page displayed", timeout: 10) { ctx.isDisplayed(d, w, t["m"]) }
      let main = try ctx.unwrap(d.e2eBrowser(tabID: t["m"]), "main browser")
      let mainContainer = try ctx.unwrap(main.view.superview, "main page container")
      let sideTab = try ctx.unwrap(app.library.workspaces.flatMap(\.tabs).first { $0.id.uuidString == t["s"] }, "side page")
      try await self.windowAtRest(ctx, "initial frames settled", in: w)
      @MainActor func frames(_ side: Bool) -> [NSRect] {
        var out = [mainContainer.convert(mainContainer.bounds, to: nil)]
        if side, let v = app.runtime.browser(for: sideTab)?.view, v.window === w { out.append(v.convert(v.bounds, to: nil)) }
        return out
      }
      @MainActor func same(_ a: [NSRect], _ b: [NSRect]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy {
          abs($0.minX - $1.minX) < 1 && abs($0.maxX - $1.maxX) < 1 && abs($0.minY - $1.minY) < 1 && abs($0.maxY - $1.maxY) < 1
        }
      }
      @MainActor func poll(_ seconds: Double, _ done: () -> Bool) async -> Bool {
        await ctx.poll(timeout: seconds, interval: 0.004, done)
      }
      /// Settled: the same frames on 3 polls in a row, not `from`.
      @MainActor func settle(from: [NSRect], side: Bool) async -> [NSRect]? {
        var last = frames(side), still = 0
        let ok = await poll(2.0) {
          let now = frames(side)
          still = same(now, last) && !same(now, from) ? still + 1 : 0
          last = now
          return still >= 3
        }
        return ok ? last : nil
      }
      var missed: [String] = []
      var done = 0
      @MainActor func run(_ label: String, side: Bool, _ toggle: @MainActor () -> Void) async {
        let start = frames(side)
        for (round, delay) in [0.035, 0.05, 0.07, 0.09, 0.11, 0.13, 0.16, 0.04, 0.06, 0.08, 0.1, 0.12].enumerated() {
          toggle()
          guard await settle(from: start, side: side) != nil else {
            missed.append("\(label) round \(round): the toggle didn't move the cards (\(frames(side)))"); return
          }
          await ctx.sleep(delay)   // post-settle delay schedule (35-160 ms) before toggling back
          toggle()
          done += 1
          if !(await poll(2.0) { same(frames(side), start) }) {
            missed.append(String(format: "%@ round %d: undone %.0f ms after it settled, the cards stayed at %@ (were %@)",
                                 label, round, delay * 1000, "\(frames(side))", "\(start)"))
            // Back to the start for the next round, if the state can get there.
            toggle(); _ = await poll(2.0) { same(frames(side), start) }
            if !same(frames(side), start) { return }
          }
          _ = await ctx.poll(timeout: 3) { w.contentView.map { Self.layersAtRest(in: $0) } ?? true }
        }
      }
      let sidebar: @MainActor () -> Void = { delegate.toggleSidebar(nil) }
      let focus: @MainActor () -> Void = { app.setFocusMode(!app.focus.focusMode) }
      // Panel closed.
      await run("⌘← panel closed", side: false, sidebar)
      await run("focus panel closed", side: false, focus)
      // A side page open.
      app.actions.toggleTabInSideView(sideTab)
      if !app.rightPanel.showing { app.effects.setSplitScreen(open: true) }
      try await ctx.waitUntil("the side page shows", timeout: 10) {
        app.runtime.browser(for: sideTab)?.view.window === w
          && (w.contentView.flatMap(RightPanelFrames.sideCardHost(in:))?.phase ?? .shown) == .shown
      }
      try await self.windowAtRest(ctx, "side page open settled", in: w)
      await run("⌘← side page open", side: true, sidebar)
      await run("focus side page open", side: true, focus)
      ctx.log("\(done) undone, \(missed.count) missed")
      ctx.expect(missed.isEmpty, "⌘← and focus mode over and over: every toggle back takes the cards back", missed.joined(separator: "; "))
    }
    // ⌘→ with a Peek up: Peek's blur and dim over the side card slide with
    // it. Drawn in the root's modal layer, it stayed where the card rests: opening, over the main card's right edge until
    // the card arrived; closing, the card slid out from under it. On every frame a screen recording gets, along a row
    // through both pages' colored band under the Peek's buttons: no red seen through two blurs (the side card's over the
    // main card's) in a run wider than an edge's antialiasing (3 pt), and no blue the blur doesn't cover (pure blue: the side page with
    // nothing over it). At rest, both cards blurred; the Peek closed, the side card clear; back, blurred again.
    s.test("right panel: cmd-right with a Peek up, the side card's blur slides with it, opening and closing", timeout: 120,
           requires: [.shellDriver, .foreground, .fixtures, .realEngine, .captures]) { ctx in
      guard E2EWindowStream.isAvailable else { try ctx.skip("no Screen Recording permission") }
      // Our flat color (Reduce Transparency, or a macOS ours can't draw on) covers both pages whole: nothing to see through.
      if MaxGlass.drawsFlat { try ctx.skip("our flat color shows here (Reduce Transparency, or a macOS ours can't draw on): no glass to see through") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let scheme = app.colorScheme
      app.colorScheme = .light
      @MainActor func peek() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = app.cards.windowTop, app.runtime.isPeek(handle) else { return nil }
        return handle
      }
      @MainActor func closePeek() {
        guard let handle = peek() else { return }
        app.modals.dismissPopup(browserID: handle.id)
        app.runtime.closePeek(handle)
        app.updateMouseShield()
      }
      let sideViewWas = app.rightPanel.sideViewType
      defer {
        closePeek()
        if app.rightPanel.isShowingOrOpening { app.toggleSplitScreen() }
        app.rightPanel.sideViewType = sideViewWas
        app.colorScheme = scheme
      }
      if app.rightPanel.isShowingOrOpening {
        app.toggleSplitScreen()
        try await ctx.waitUntil("initial panel closed", timeout: 3) { !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening }
        try await self.windowAtRest(ctx, "initial panel closed settled", in: w)
      }
      let t = try await ctx.workspace(d, "Peek blur", tree: [("m", []), ("s", [])],
                                      urls: [try ctx.fixture("/theme/red.html"), try ctx.fixture("/theme/blue.html")])
      try await ctx.clickRow(d, w, t["m"])
      try await ctx.waitUntil("main page displayed", timeout: 10) { ctx.isDisplayed(d, w, t["m"]) }
      let main = try ctx.unwrap(d.e2eBrowser(tabID: t["m"]), "main browser")
      try await ctx.waitUntil("main page loaded", timeout: 10) { !main.state.isLoading }
      let sideTab = try ctx.unwrap(app.library.workspaces.flatMap(\.tabs).first { $0.id.uuidString == t["s"] }, "side page")
      app.actions.toggleTabInSideView(sideTab)
      if !app.rightPanel.showing { app.effects.setSplitScreen(open: true) }
      let content = try ctx.unwrap(w.contentView, "content view")
      let sideHost = try ctx.unwrap(RightPanelFrames.sideCardHost(in: content), "the side card's host")
      try await ctx.waitUntil("the side page shows", timeout: 10) {
        app.displayedSecondaryTab === sideTab && app.runtime.browser(for: sideTab)?.view.window === w && sideHost.phase == .shown
      }
      try await self.windowAtRest(ctx, "side page settled before Peek", in: w)
      // A Peek of the green page: ⌘⌥-click on a link put in the main one.
      _ = try await main.evaluateJavaScript("""
        (() => { const a = document.createElement('a'); a.id = 'pk'; a.href = '/theme/green.html'; a.textContent = 'peek';
          a.style.cssText = 'position:fixed;left:30px;top:220px;font-size:28px;background:#fff;padding:8px';
          document.body.appendChild(a); return true })()
        """)
      await E2EInput.click(at: try await ctx.windowPoint(for: "#pk", handle: main), in: w, modifiers: [.command, .option])
      try await ctx.waitUntil("Peek shows", timeout: 6) { peek() != nil }
      let p = try ctx.unwrap(peek(), "peek")
      try await ctx.waitUntil("its page loads", timeout: 10) {
        p.state.url?.path == "/theme/green.html" && !p.state.isLoading && p.view.superview?.layer?.mask == nil
      }
      try await self.windowAtRest(ctx, "Peek settled", in: w)
      // Through the pages' bands (160 pt), under the Peek's buttons (they end 8 + 4 × 36 + 3 × 8 pt below its top, which
      // is the card's, 46 pt above the page's: 130 pt into the page). 25 pt above the band's bottom, out of where the
      // main card's own blur mixes its red with the white under the band (lighter, it reads as red seen through two blurs).
      let row = w.frame.height - main.view.convert(main.view.bounds, to: nil).maxY + 135
      @MainActor func still() async -> RightPanelFrames.BlurRow? {
        guard let stream = try? await E2EWindowStream.start(w, maxFrames: 30) else { return nil }
        await ctx.sleep(0.2)   // real-time E2EWindowStream sampling window
        return await stream.stop().last.map { RightPanelFrames.blurScan($0.image, row: row, scale: w.backingScaleFactor * $0.contentScale) }
      }
      let rest = try ctx.unwrap(await still(), "a frame at rest")
      ctx.log("at rest with a Peek: \(rest)")
      ctx.expect(rest.blurredRed > 20 && rest.blurredBlue > 100 && rest.pureBlue <= 3 && rest.pink <= 3,
                 "at rest with a Peek, both cards are blurred", "\(rest)")

      @MainActor func toggle(_ what: String, open: Bool) async throws {
        let stream = try await E2EWindowStream.start(w, maxFrames: 160)
        await ctx.sleep(0.1)   // real-time E2EWindowStream pre-roll window
        let t0 = ProcessInfo.processInfo.systemUptime
        app.commandSystem?.env.run(.toggleRightPanel, keyboardShortcut: true)  // ⌘→
        _ = await ctx.poll(timeout: 1.5, interval: 0.005) { sideHost.phase == (open ? .shown : .hidden) }
        await ctx.sleep(0.4)   // real-time E2EWindowStream post-roll window
        let frames = await stream.stop()
        var lines: [String] = [], worstPink: CGFloat = 0, worstPure: CGFloat = 0, worst = -1, moving = 0
        var edges: [(index: Int, x: CGFloat)] = []
        var previous: CGFloat?
        for (i, f) in frames.enumerated() {
          let r = RightPanelFrames.blurScan(f.image, row: row, scale: w.backingScaleFactor * f.contentScale)
          if let red = r.redEnd {
            if let previous, abs(previous - red) > 0.5 { moving += 1 }
            previous = red
            edges.append((i, red))
          }
          if max(r.pink, r.pureBlue) > max(worstPink, worstPure, 0.001) { worst = i }
          worstPink = max(worstPink, r.pink)
          worstPure = max(worstPure, r.pureBlue)
          lines.append(String(format: "%7.1fms %@", (f.time - t0) * 1000, "\(r)"))
        }
        ctx.attach(Data(lines.joined(separator: "\n").utf8), name: "\(what)-frames.txt", allowedWhenPrivate: true)
        // Captures: the frame halfway through the slide (the main card's edge halfway), and the worst.
        if let first = edges.first?.x, let last = edges.last?.x,
           let mid = edges.min(by: { abs($0.x - (first + last) / 2) < abs($1.x - (first + last) / 2) }),
           let png = E2ECapture.pngData(frames[mid.index].image) {
          ctx.attach(png, name: "\(what)-mid.png")
        }
        if worst >= 0, let png = E2ECapture.pngData(frames[worst].image) { ctx.attach(png, name: "\(what)-worst.png") }
        ctx.log(String(format: "%@: %d frames (%d moving); red through two blurs up to %.1f pt, the side page unblurred up to %.1f pt (worst frame #%d)",
                       what, frames.count, moving, worstPink, worstPure, worst))
        ctx.expect(app.rightPanel.showing == open && sideHost.phase == (open ? .shown : .hidden), "\(what): the panel \(open ? "opened" : "closed")",
                   "\(sideHost.phase)")
        ctx.expect(moving >= 3, "\(what): frames recorded while the cards move", "\(moving) of \(frames.count)")
        ctx.expect(worstPink <= 3, "\(what): the side card's blur never lies over the main card",
                   String(format: "%.1f pt of red seen through two blurs", worstPink))
        ctx.expect(worstPure <= 3, "\(what): the side page is under its blur on every frame",
                   String(format: "%.1f pt of it unblurred", worstPure))
      }
      for round in 1...2 {
        try await toggle("peek-close-\(round)", open: false)
        try await self.windowAtRest(ctx, "after peek-close-\(round)", in: w)
        try await toggle("peek-open-\(round)", open: true)
        try await self.windowAtRest(ctx, "after peek-open-\(round)", in: w)
      }
      // The Peek closed with the panel open: the side card clear; back (Undo): blurred again.
      closePeek()
      try await ctx.waitUntil("Peek closed", timeout: 3) { peek() == nil }
      try await self.windowAtRest(ctx, "Peek closed settled", in: w)
      let clear = try ctx.unwrap(await still(), "a frame with no Peek")
      ctx.expect(clear.pureBlue > 100 && clear.pink <= 3, "the Peek closed: the side card's blur has gone", "\(clear)")
      app.undo()
      try await ctx.waitUntil("Peek back", timeout: 6) { peek() != nil }
      try await self.windowAtRest(ctx, "Peek restored settled", in: w)
      let back = try ctx.unwrap(await still(), "a frame with the Peek back")
      ctx.expect(back.blurredBlue > 100 && back.pureBlue <= 3 && back.pink <= 3, "the Peek back: the side card blurred again", "\(back)")
    }
  }
}

/// How ⌘→ performs: 10 opens and closes with a side page, then 10
/// with the glass side view, recorded: a screen recording (`E2EWindowStream`, every frame the window server shows, with
/// the time it showed it) in either GPU mode. Window captures (`E2EScreenSampler`) keep a frame's image only when the
/// window changed enough since the last one kept, so a gap between two kept ones can hold frames shown on time. Per toggle:
/// the time from the ⌘→ to the first frame that moves (the main card's red edge), the frames over the slide that came late
/// (more than 1.5 display frames after the last) and the longest gap, the main thread's CPU from the ⌘→ to the slide's end
/// (its time per frame of the slide too), the root's layouts, and the pages' Chromium resizes. Logged as medians and
/// worst cases for before / after comparisons; checks only that frames were recorded. Its own suite, run only when named
/// (`uiperf-right-panel`): about two minutes, for comparisons, not in every `ui` run.
final class UIRightPanelPerfSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("uiperf-right-panel", explicitOnly: true) { s in
      s.summary = "⌘→ opening and closing the right panel, 10 times each: first moving frame, late frames, main-thread CPU (comparisons)."
      UISuites().addRightPanelPerfTests(s)
    },
    // The same with four pinned extensions in a 1040 pt window: each open folds pins into the Extensions button (and
    // buttons into the "…"), and each close brings them back.
    E2ESuite("uiperf-right-panel-pins", explicitOnly: true) { s in
      s.summary = "⌘→ as uiperf-right-panel, with four pinned extensions folding as the row narrows (comparisons)."
      UISuites().addRightPanelPerfTests(s, pins: true)
    }]
  }
}

private struct Toggle {
  var kind: String; var firstMove, late, worstGap, cpu, cpuPerFrame: Double
  var layouts, resizes, mainResizes, mainSettles, sideWidths: Int
}

private final class Samples {
  var cpu: [(time: TimeInterval, ms: Double)] = []; var sideWidths = Set<Int>()
  var mainWidth: CGFloat = 0; var mainResizes = 0; var mainSettles = 0
}

extension UISuites {
  func addRightPanelPerfTests(_ s: E2ESuite, pins: Bool = false) {
    s.test(pins ? "right panel perf: cmd-right opening and closing, 10 times each with a side page and the glass side view, four pinned extensions folding"
                : "right panel perf: cmd-right opening and closing, 10 times each with a side page and the glass side view", timeout: 480,
           requires: [.shellDriver, .foreground, .fixtures, .realEngine, .captures]) { ctx in
      if !E2EWindowStream.isAvailable { try ctx.skip("no Screen Recording permission") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let scheme = app.colorScheme
      app.colorScheme = .light
      let countersWere = ShellPerfCounters.enabled
      ShellPerfCounters.enabled = true
      defer {
        ShellPerfCounters.enabled = countersWere
        if app.rightPanel.isShowingOrOpening { app.toggleSplitScreen() }
        app.colorScheme = scheme
      }
      if app.rightPanel.isShowingOrOpening {
        app.toggleSplitScreen()
        try await ctx.waitUntil("initial panel closed", timeout: 3) { !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening }
        try await self.windowAtRest(ctx, "initial panel closed settled", in: w)
      }
      let t = try await ctx.workspace(d, "Perf", tree: [("m", []), ("s", [])],
                                      urls: [try ctx.fixture("/theme/red.html"), try ctx.fixture("/theme/blue.html")])
      try await ctx.clickRow(d, w, t["m"])
      try await ctx.waitUntil("main page displayed", timeout: 10) { ctx.isDisplayed(d, w, t["m"]) }
      if pins {
        let model = try ctx.unwrap(app.extensions?.model, "extensions")
        let wsID = try ctx.unwrap(UUID(uuidString: t.ws), "workspace id")
        let made = [try await ctx.probeExtension(),
                    try await Self.madeExtension(ctx, name: "Reading List", symbol: "bookmark.fill", color: .systemOrange),
                    try await Self.madeExtension(ctx, name: "Night Owl", symbol: "moon.fill", color: .systemPurple),
                    try await Self.madeExtension(ctx, name: "Clip Notes", symbol: "paperclip", color: .systemGreen)]
        for info in made {
          try await ctx.waitUntil("Dew lists \(info.name)", timeout: 10) { model.installed.contains { $0.id == info.id } }
          model.setPinned(info.id, in: wsID, pinned: true)
        }
        let (frame, layout) = (w.frame, app.preferences.buttonLayout)
        ctx.onCleanup {
          for info in made { model.setPinned(info.id, in: wsID, pinned: false) }
          app.preferences.buttonLayout = layout
          w.setFrame(frame, display: true)
        }
        app.preferences.buttonLayout = .standard
        w.setFrame(NSRect(x: frame.minX, y: frame.minY, width: 1040, height: frame.height), display: true)
        try await self.windowAtRest(ctx, "pinned extensions window settled", in: w)
        let shown = made.filter { UIAnchors.visibleFrame("extension.pinned.\(t.ws).\($0.id)", in: w) != nil }.count
        ctx.log("pins: \(shown) of \(made.count) pinned shown with the panel closed")
      }
      let main = try ctx.unwrap(d.e2eBrowser(tabID: t["m"]), "main browser")
      let sideTab = try ctx.unwrap(app.library.workspaces.flatMap(\.tabs).first { $0.id.uuidString == t["s"] }, "side page")
      try await self.windowAtRest(ctx, "perf setup settled", in: w)
      let content = try ctx.unwrap(w.contentView, "content view")
      let mainContainer = try ctx.unwrap(main.view.superview, "main page container")
      @MainActor func windowFrame(_ v: NSView) -> NSRect { v.convert(v.bounds, to: nil) }
      var bands: [NSView] = []
      func walk(_ v: NSView) {
        if v is ToolbarBandFillView { bands.append(v) }
        for sub in v.subviews { walk(sub) }
      }
      walk(content)
      let band = try ctx.unwrap(bands.min { abs(windowFrame($0).minX - windowFrame(mainContainer).minX)
        < abs(windowFrame($1).minX - windowFrame(mainContainer).minX) }, "main band")
      let bandRow = w.frame.height - windowFrame(band).minY - 4
      let frameInterval = 1.0 / Double(w.screen?.maximumFramesPerSecond ?? 60)

      var toggles: [Toggle] = []

      @MainActor func toggle(_ kind: String) async throws {
        let samples = Samples()
        samples.mainWidth = main.view.frame.width
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, _ in
          MainActor.assumeIsolated {
            samples.cpu.append((ProcessInfo.processInfo.systemUptime, RightPanelFrames.mainThreadCPU()))
            let width = main.view.frame.width
            if abs(width - samples.mainWidth) > 1 { samples.mainResizes += 1 } else if abs(width - samples.mainWidth) > 0.01 { samples.mainSettles += 1 }
            samples.mainWidth = width
            if let side = app.runtime.browser(for: sideTab)?.view, side.window != nil { samples.sideWidths.insert(Int(side.frame.width.rounded())) }
          }
        }
        let stream = try await E2EWindowStream.start(w)
        await ctx.sleep(0.2)   // real-time capture pre-roll window
        ShellPerfCounters.reset()
        let layoutsAtKey = SidebarCellCounters.rootLayouts
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        let key = ProcessInfo.processInfo.systemUptime
        let cpuAtKey = RightPanelFrames.mainThreadCPU()
        app.toggleSplitScreen()  // what ⌘→ runs (`toggleRightPanel`)
        await ctx.sleep(1.0)   // real-time capture recording window across full slide transition
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
        let layouts = SidebarCellCounters.rootLayouts - layoutsAtKey, resizes = ShellPerfCounters.pageResizes
        let frames = await stream.stop()
        // The main card's visible right edge on each frame (its band's red).
        let edges: [(time: TimeInterval, x: CGFloat)] = frames.compactMap { f in
          guard let red = RightPanelFrames.scan(f.image, row: bandRow, scale: w.backingScaleFactor * f.contentScale).red else { return nil }
          return (f.time, red.upperBound)
        }
        guard let before = edges.last(where: { $0.time < key })?.x ?? edges.first?.x,
              let firstMove = edges.first(where: { $0.time >= key && abs($0.x - before) > 1 }) else {
          ctx.log("\(kind): no frame moved"); return
        }
        let settledAt = edges.last(where: { $0.time >= firstMove.time && abs($0.x - (edges.last?.x ?? $0.x)) > 0.5 })?.time ?? firstMove.time
        let end = edges.first(where: { $0.time > settledAt })?.time ?? settledAt
        let slide = edges.filter { $0.time >= firstMove.time && $0.time <= end }
        let gaps = zip(slide.dropFirst(), slide).map { $0.time - $1.time }
        let late = gaps.filter { $0 > 1.5 * frameInterval }.count
        let cpuAtEnd = samples.cpu.first(where: { $0.time >= end })?.ms ?? samples.cpu.last?.ms ?? cpuAtKey
        let slideFrames = max(1, Int(((end - firstMove.time) / frameInterval).rounded()))
        let one = Toggle(kind: kind, firstMove: (firstMove.time - key) * 1000, late: Double(late), worstGap: (gaps.max() ?? 0) * 1000,
                         cpu: cpuAtEnd - cpuAtKey, cpuPerFrame: (cpuAtEnd - cpuAtKey) / Double(slideFrames), layouts: layouts,
                         resizes: resizes, mainResizes: samples.mainResizes, mainSettles: samples.mainSettles,
                         sideWidths: samples.sideWidths.count)
        toggles.append(one)
        ctx.log(String(format: "%@: first move %.0f ms after the key, slide %.0f ms (%d frames, %d late, longest gap %.0f ms), main thread %.1f ms CPU (%.2f ms per frame), %d root layouts, main page resized %d (+%d sub-point settles), all pages' frame size changes %d, side page widths %d",
                       kind, one.firstMove, (end - firstMove.time) * 1000, slide.count, late, one.worstGap, one.cpu, one.cpuPerFrame,
                       layouts, one.mainResizes, one.mainSettles, resizes, one.sideWidths))
      }

      // With a side page.
      app.actions.toggleTabInSideView(sideTab)
      if !app.rightPanel.showing { app.effects.setSplitScreen(open: true) }
      try await ctx.waitUntil("the side page shows", timeout: 10) {
        app.displayedSecondaryTab === sideTab && app.runtime.browser(for: sideTab)?.view.window === w
      }
      try await self.windowAtRest(ctx, "perf side page settled", in: w)
      for _ in 0..<10 {
        try await toggle("page close"); await ctx.sleep(0.6)   // perf inter-toggle cooldown
        try await toggle("page open"); await ctx.sleep(0.6)    // perf inter-toggle cooldown
      }
      // The glass side view.
      app.actions.toggleTabInSideView(sideTab)
      try await ctx.waitUntil("side tab returned to main", timeout: 3) { !sideTab.displayInSideView }
      if app.rightPanel.isShowingOrOpening {
        app.toggleSplitScreen()
        try await ctx.waitUntil("panel closed before glass perf", timeout: 3) {
          !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening
            && (RightPanelFrames.sideCardHost(in: content)?.phase ?? .hidden) == .hidden
        }
      }
      // The side page back in the list merges the sidebar's main and side lists: the main page's row moves up a row,
      // and a click at where it was lands on the side page's row. The click goes once the window is at rest.
      try await self.windowAtRest(ctx, "perf glass sidebar settled", in: w)
      try await ctx.clickRow(d, w, t["m"])
      try await ctx.waitUntil("main page displayed before glass perf", timeout: 3) { ctx.isDisplayed(d, w, t["m"]) }
      try await self.windowAtRest(ctx, "perf glass setup settled", in: w)
      for _ in 0..<10 {
        try await toggle("glass open"); await ctx.sleep(0.6)   // perf inter-toggle cooldown
        try await toggle("glass close"); await ctx.sleep(0.6)  // perf inter-toggle cooldown
      }
      for kind in ["page open", "page close", "glass open", "glass close"] {
        let some = toggles.filter { $0.kind == kind }
        func stat(_ key: KeyPath<Toggle, Double>, _ worst: ([Double]) -> Double? = { $0.max() }) -> String {
          let values = some.map { $0[keyPath: key] }
          return String(format: "%.1f / %.1f", RightPanelFrames.median(values), worst(values) ?? 0)
        }
        ctx.log("summary \(kind) (\(some.count) runs, median / worst): first move ms \(stat(\.firstMove)); late frames \(stat(\.late)); "
                + "longest gap ms \(stat(\.worstGap)); main thread CPU ms \(stat(\.cpu)); per frame ms \(stat(\.cpuPerFrame)); "
                + "root layouts \(some.map(\.layouts).sorted()); main page resizes \(some.map(\.mainResizes).sorted()) "
                + "(+ settles \(some.map(\.mainSettles).sorted())); all frame size changes \(some.map(\.resizes).sorted()); "
                + "side page widths \(some.map(\.sideWidths).sorted())")
      }
      ctx.expect(toggles.count >= 32, "toggles measured", "\(toggles.count) of 40")
    }
  }
}

/// What the right panel's tests read from a frame and from the main thread.
enum RightPanelFrames {
  struct Row { var red: ClosedRange<CGFloat>?; var tintedPastRed: CGFloat; var blue: ClosedRange<CGFloat>? }

  /// Along a row (points from the window's left): the main card's solid red, how much tinted red (red seen through
  /// something) lies past it, and the side page's solid blue.
  static func scan(_ image: CGImage, row: CGFloat, scale: CGFloat) -> Row {
    let y = Int((row * scale).rounded(.down))
    guard y >= 0, y < image.height, let line = image.cropping(to: CGRect(x: 0, y: y, width: image.width, height: 1)),
          let space = CGColorSpace(name: CGColorSpace.sRGB) else { return Row(tintedPastRed: 0) }
    let n = line.width
    var buf = [UInt8](repeating: 0, count: n * 4)
    guard let c = CGContext(data: &buf, width: n, height: 1, bitsPerComponent: 8, bytesPerRow: n * 4, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return Row(tintedPastRed: 0) }
    c.draw(line, in: CGRect(x: 0, y: 0, width: n, height: 1))
    func px(_ x: Int) -> (Int, Int, Int) { (Int(buf[x * 4]), Int(buf[x * 4 + 1]), Int(buf[x * 4 + 2])) }
    func red(_ x: Int) -> Bool { let (r, g, b) = px(x); return r > 200 && g < 70 && b < 70 }
    func tinted(_ x: Int) -> Bool { let (r, g, b) = px(x); return !red(x) && r > g + 50 && r > b + 50 }
    func blue(_ x: Int) -> Bool { let (r, g, b) = px(x); return b > 200 && r < 70 && g < 70 }
    func span(_ test: (Int) -> Bool) -> ClosedRange<CGFloat>? {
      guard let first = (0..<n).first(where: test), let last = (0..<n).last(where: test) else { return nil }
      return CGFloat(first) / scale...CGFloat(last + 1) / scale
    }
    let redSpan = span(red)
    let from = redSpan.map { Int(($0.upperBound * scale).rounded(.up)) } ?? 0
    let tintedCount = from < n ? (from..<n).filter(tinted).count : 0
    return Row(red: redSpan, tintedPastRed: CGFloat(tintedCount) / scale, blue: span(blue))
  }

  /// Along a row behind a Peek (points): red seen through one blur (the main card's), the longest run of red seen through
  /// two (pink: the side card's blur over the main card), blue through a blur, the longest run of pure blue (the side page
  /// with nothing over it), and where the red ends.
  struct BlurRow: CustomStringConvertible {
    var blurredRed: CGFloat; var pink: CGFloat; var blurredBlue: CGFloat; var pureBlue: CGFloat; var redEnd: CGFloat?
    var description: String {
      String(format: "red %.0f pt, through two blurs %.1f, blue %.0f, unblurred %.1f, red ends %@", blurredRed, pink, blurredBlue, pureBlue,
             redEnd.map { String(format: "%.1f", $0) } ?? "-")
    }
  }

  static func blurScan(_ image: CGImage, row: CGFloat, scale: CGFloat) -> BlurRow {
    let none = BlurRow(blurredRed: 0, pink: 0, blurredBlue: 0, pureBlue: 0)
    let y = Int((row * scale).rounded(.down))
    guard y >= 0, y < image.height, let line = image.cropping(to: CGRect(x: 0, y: y, width: image.width, height: 1)),
          let space = CGColorSpace(name: CGColorSpace.sRGB) else { return none }
    let n = line.width
    var buf = [UInt8](repeating: 0, count: n * 4)
    guard let c = CGContext(data: &buf, width: n, height: 1, bitsPerComponent: 8, bytesPerRow: n * 4, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return none }
    c.draw(line, in: CGRect(x: 0, y: 0, width: n, height: 1))
    // Pink and pure blue as their longest run: each red edge along the row (the Peek leaves a strip of the main card on
    // each side) antialiases a pixel or two to pink; a blur over the wrong place is one wide run.
    var red = 0, pink = 0, blue = 0, pure = 0, redEnd: Int?, pinkRun = 0, pureRun = 0
    for x in 0..<n {
      let (r, g, b) = (Int(buf[x * 4]), Int(buf[x * 4 + 1]), Int(buf[x * 4 + 2]))
      // Blurred once: about (220, 56, 56); through two: about (208, 95, 99) to (204, 111, 125); pure page red would be 255, 0, 0.
      if r > 180, g < 75, b < 75 { red += 1; redEnd = x; pinkRun = 0 }
      else if r > 170, g >= 75, g <= 175, r - g > 45, abs(g - b) < 45 { pinkRun += 1; pink = max(pink, pinkRun) }
      else { pinkRun = 0 }
      // Blurred: about (63, 63, 226); the page with nothing over it: (0, 0, 255).
      if b > 245, r < 25, g < 25 { pureRun += 1; pure = max(pure, pureRun) } else {
        pureRun = 0
        if b > 180, r >= 25, r < 110, g < 110 { blue += 1 }
      }
    }
    return BlurRow(blurredRed: CGFloat(red) / scale, pink: CGFloat(pink) / scale, blurredBlue: CGFloat(blue) / scale,
                   pureBlue: CGFloat(pure) / scale, redEnd: redEnd.map { CGFloat($0 + 1) / scale })
  }

  /// The right panel's side card host in a window's view tree (`SideCardHostView`).
  @MainActor static func sideCardHost(in view: NSView) -> SideCardHostView? {
    if let host = view as? SideCardHostView { return host }
    for sub in view.subviews { if let host = sideCardHost(in: sub) { return host } }
    return nil
  }

  static func text(_ r: ClosedRange<CGFloat>?) -> String { r.map { String(format: "%.0f…%.0f", $0.lowerBound, $0.upperBound) } ?? "-" }

  /// The calling thread's CPU time so far (user + system), in ms: the main thread's, called there.
  static func mainThreadCPU() -> Double {
    var info = thread_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<natural_t>.size)
    let port = mach_thread_self()
    defer { mach_port_deallocate(mach_task_self_, port) }
    let kr = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
    }
    guard kr == KERN_SUCCESS else { return 0 }
    return Double(info.user_time.seconds + info.system_time.seconds) * 1000
      + Double(info.user_time.microseconds + info.system_time.microseconds) / 1000
  }

  static func median(_ values: [Double]) -> Double {
    let sorted = values.sorted()
    guard !sorted.isEmpty else { return 0 }
    return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
  }
}
