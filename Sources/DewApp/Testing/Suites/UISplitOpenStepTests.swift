#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import ApplicationServices
import DewCore

/// At the end of every main run-loop pass from the press on (after the window's commit): whether the side views' Home
/// was in the window at any of them (its rows' E2E anchors), and the first pass whose main card had moved (its page's
/// container laid out narrower: the opened panel is drawn).
@MainActor private final class OpenPass {
  var homeSeen = false
  var at: CFTimeInterval?
  var base: CGRect?
}

/// ⌘→ split open: the old open (`DEW_SPLIT_OLD=1`) made the side card twice. At the open's width step the
/// side page wasn't shown yet, so the side card was built as the side views' Home (its buttons and rows on glass) and,
/// a turn later, taken out again for the page's card. Now the page goes into the card at the
/// width step itself (`AppState.showSidePageAtOpenStep`), before the card is drawn: the pass that opens the card
/// already holds the side page. Checked with no accessibility client and then with one reading the whole AX tree before
/// every press (more is done for each view joining the window then). `DEW_SPLIT_OLD=1` keeps the old open: the check is
/// turned around there (the page comes after the step), so both arms run the same test.
extension UISuites {
  func addSplitOpenStepTests(_ s: E2ESuite) {
    // The Main / Side title tints on the interactive spring as the focus moves between the split's pages: its old tint
    // fades out over the new (`expectMotion`, the label's still). In front: the focus moves with the app active, as a
    // person's.
    s.test("split: the Main and Side titles in the sidebar tint to the focused page on a spring",
           timeout: 90, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      try await ctx.env.ensureForeground(w)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let panel = app.rightPanel
      let (wasType, wasShowing) = (panel.sideViewType, panel.showing)
      let ids = try await ctx.workspace(d, "Split tint", tree: [("main", [])], urls: [try ctx.fixture("/nav/a.html")])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      await d.e2eSelectWorkspace(id: ids.ws)
      _ = try await ctx.readyBrowser(d, w, try ctx.unwrap(ids["main"], "main page"))
      let side = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/nav/c.html"), switchToTab: true,
                                                      displayInSideView: true), "side page")
      ctx.onCleanup {
        workspace.liveState.focusedOn = .primary
        if panel.isShowingOrOpening { app.toggleSplitScreen() }
        panel.sideViewType = wasType
        if wasShowing { panel.showing = true }
      }
      try await ctx.waitUntil("the split screen shows", timeout: 10) { panel.showing }
      // The side page loaded and the sidebar settled: a list reload landing on the focus change's pass gives the titles
      // to other rows, which start over with no tint to fade from (the AppKit list's reuse).
      try await ctx.waitUntil("the side page loaded", timeout: 20) {
        d.e2eBrowser(tabID: side.id.uuidString).map { !$0.state.isLoading && $0.state.url != nil } == true
      }
      workspace.liveState.focusedOn = .primary
      _ = try await ctx.visibleControl("sidebar.section.main", in: w, "the Main title", timeout: 5)
      // The list settled: the Main title's view the same one, in a still list, for three reads in a row (a reload hands
      // the title to another row).
      try await ctx.waitUntilSteady("the sidebar's list settled", timeout: 5) {
        guard let title = E2EViewFrames.tagged("sidebar.section.main", in: w)?.view,
              let list = title.enclosingScrollView,
              !E2EViewAnimation.hasActiveAnimation(in: list) else { return nil as ObjectIdentifier? }
        return ObjectIdentifier(title)
      }
      try await ctx.expectMotion(w, "pixel/sidebar/section-title/main-to-side", of: "sidebar.section.main", "the Main title's tint",
                                 fade: .leaves) {
        workspace.liveState.focusedOn = .secondary
      }
      try await ctx.waitUntilStill("the Main title's tint settled") { E2EViewFrames.tagged("sidebar.section.main", in: w)?.view }
      try await ctx.captureMotion(w, "pixel/sidebar/section-title/side-to-main", appearance: "light",
                                  frames: [0, 15, 30, 45, 60, 90, 120, 150, 200, 300]) {
        workspace.liveState.focusedOn = .primary
      }
    }

    s.test("split: ⌘→ puts the side page in the side card in the open's own pass, with and without an accessibility client; ⌘→ again closes it",
           timeout: 120, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let panel = app.rightPanel
      let (wasType, wasShowing) = (panel.sideViewType, panel.showing)
      let ids = try await ctx.workspace(d, "Split open step", tree: [("main", [])], urls: [try ctx.fixture("/nav/a.html")])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      await d.e2eSelectWorkspace(id: ids.ws)
      let mainID = try ctx.unwrap(ids["main"], "main page")
      _ = try await ctx.readyBrowser(d, w, mainID)
      let side = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/nav/c.html"), switchToTab: true,
                                                      displayInSideView: true), "side page")
      let sideID = side.id.uuidString
      ctx.onCleanup {
        workspace.liveState.focusedOn = .primary
        if panel.isShowingOrOpening { app.toggleSplitScreen() }
        panel.sideViewType = wasType
        if wasShowing { panel.showing = true }
      }
      try await ctx.waitUntil("the split screen shows the side page", timeout: 10) {
        panel.showing && d.e2eBrowser(tabID: sideID)?.view.window === w
      }
      let browser = try ctx.unwrap(d.e2eBrowser(tabID: sideID), "the side page's browser")
      try await ctx.waitUntil("the side page loaded", timeout: 20) { !browser.state.isLoading && browser.state.url != nil }
      let mainTabID = try ctx.unwrap(UUID(uuidString: mainID), "main page id")
      @MainActor func mainCardFrame(_ app: AppState) -> CGRect? {
        guard let tab = app.displayedPrimaryTab, tab.id == mainTabID,
              let container = app.runtime.browser(for: tab)?.view.superview, container.window != nil else { return nil }
        return container.convert(container.bounds, to: nil)
      }
      // The main page keeps the keyboard, so ⌘→ goes to Dew (a field in the side page would take it).
      workspace.liveState.focusedOn = .primary
      app.toggleSplitScreen()
      try await ctx.waitUntil("closed again", timeout: 3) { !panel.isShowingOrOpening }
      try await ctx.waitUntil("the side page left the window", timeout: 3) { browser.view.window !== w }
      try await ctx.waitUntilSteady("panel close settled", timeout: 3) { mainCardFrame(app) }

      let old = AppState.splitOpensOld
      if old { ctx.log("DEW_SPLIT_OLD=1: the old open (the page after the width step); its check is turned around") }
      @MainActor func watchOpen(_ record: OpenPass) -> CFRunLoopObserver? {
        record.base = mainCardFrame(app)
        let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
        let observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, 2_000_010) { [weak app] _, _ in
          MainActor.assumeIsolated {
            guard let app, let window = app.window else { return }
            if UIAnchors.frame("sideView.home.askDew", in: window) != nil { record.homeSeen = true }
            if record.at == nil, let base = record.base, let now = mainCardFrame(app), abs(now.maxX - base.maxX) >= 0.5 {
              record.at = CACurrentMediaTime()
            }
          }
        }
        if let observer { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes) }
        return observer
      }

      /// The app's accessibility tree read in-process, as an assistive app reads it. The element count.
      @MainActor func readAXTree() -> Int {
        var n = 0
        func walk(_ e: AXUIElement, _ depth: Int) {
          n += 1
          guard depth < 60, n < 30000 else { return }
          var v: CFTypeRef?
          for a in ["AXRole", "AXFrame", "AXTitle"] { _ = AXUIElementCopyAttributeValue(e, a as CFString, &v) }
          guard AXUIElementCopyAttributeValue(e, "AXChildren" as CFString, &v) == .success,
                let kids = v as? [AXUIElement] else { return }
          for k in kids { walk(k, depth + 1) }
        }
        walk(AXUIElementCreateApplication(getpid()), 0)
        return n
      }

      for (arm, ax) in [("no AX client", false), ("AX client", true)] {
        var opens: [Double] = []
        for round in 1...4 {
          try await ctx.env.ensureForeground(w)
          if ax { ctx.log("\(arm) round \(round): AX elements before the press \(readAXTree())") }
          workspace.liveState.focusedOn = .primary
          w.makeFirstResponder(nil)
          await ctx.sleep(0.3)   // past the 0.1 s burst window
          let record = OpenPass()
          let observer = watchOpen(record)
          let t0 = CACurrentMediaTime()
          E2EInput.pressNow(.rightArrow, modifiers: .command, in: w)
          try await ctx.waitUntil("\(arm) round \(round): ⌘→ opens the panel", timeout: 2) { panel.showing }
          try await ctx.waitUntil("\(arm) round \(round): the side page is in the window", timeout: 2) {
            app.displayedSecondaryTab === side && browser.view.window === w
          }
          let label = "\(arm) round \(round)"
          if old {
            ctx.expect(record.homeSeen, "\(label): (old open) the side card was made as the side views' Home first")
          } else {
            ctx.expect(!record.homeSeen, "\(label): the side card is made as the page's at once: the side views' Home never in the window")
          }
          ctx.expect(panel.sideViewType == .sideWebView && PaneToolbarTint.sideShowsPage(app), "\(label): the side card is the page's card")
          // The keyboard and the engine follow after the commit, as before: the side page is visible to the engine.
          if !ctx.runner.engineIsMock {
            let visible = await ctx.poll(timeout: 2) {
              ((try? await ctx.js(browser, "document.visibilityState"))?.string ?? "") == "visible"
            }
            ctx.expect(visible, "\(label): the side page is visible to the engine")
          }
          await ShellPerf.settle(ctx, since: t0)
          if let observer { CFRunLoopObserverInvalidate(observer) }
          if let at = record.at { opens.append((at - t0) * 1000) }
          if !old { ctx.expect(!record.homeSeen, "\(label): still no Home in the window once the open has settled") }
          if round == 1 { ctx.capture(w, "split-open-\(ax ? "ax" : "noax")") }
          if ax {
            let n = readAXTree()
            ctx.log("\(label): AX elements open \(n)")
          }

          // ⌘→ again closes it: the page leaves the window after the close, as before.
          workspace.liveState.focusedOn = .primary
          w.makeFirstResponder(nil)
          await ctx.sleep(0.3)
          let c0 = CACurrentMediaTime()
          E2EInput.pressNow(.rightArrow, modifiers: .command, in: w)
          try await ctx.waitUntil("\(label): ⌘→ closes the panel", timeout: 2) { !panel.isShowingOrOpening }
          try await ctx.waitUntil("\(label): the side page leaves the window", timeout: 2) {
            app.displayedSecondaryTab == nil && browser.view.window !== w
          }
          await ShellPerf.settle(ctx, since: c0)
          if round == 1 { ctx.capture(w, "split-closed-\(ax ? "ax" : "noax")") }
        }
        let sorted = opens.sorted()
        if !sorted.isEmpty {
          let median = sorted[sorted.count / 2]
          ctx.metric("split_open_step.\(ax ? "ax" : "noax").key_to_main_card_move_ms", median, unit: "ms")
          ctx.log(String(format: "%@: key → the pass where the main card first moves, median %.1f ms (%@)", arm, median,
                         opens.map { String(format: "%.1f", $0) }.joined(separator: ", ")))
        }
      }
    }
  }
}
