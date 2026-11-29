#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

private struct Layout { let name: String; let set: @MainActor () async throws -> Void }

/// Found: dragging the window's corner as far in as it goes ended the app. The window had no minimum left (its
/// root NSHostingView cleared its 600 × 380 to 0 × 0, `MainWindow.contentMinSize`), so it went down to its title bar; a
/// page card under 2 pt wide gave `CGRect.null` for its clip, whose infinite origin put the page's view at x = −∞, and
/// the page's engine window was given a frame AppKit refuses with an exception. Each window is dragged past its own size
/// in the layouts that leave the page the least room: it stops at its minimum, and on no run-loop pass of the drag is a
/// view in it laid out at an infinite or NaN place.
extension UISuites {
  func addWindowMinimumTests(_ s: E2ESuite) {
    s.test("window: dragged to its smallest, it stops at 600 × 380 pt and the shell stays laid out",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let frame = w.frame
      // Last: the window's size and then the sidebar as they were (made small, the window floats and hides the sidebar;
      // a layout's own restore below can only give back what it found in the small window).
      let layout = app.layout
      let (floating, sidebarWidth, focus) = (layout.leftPanelFloatingEnabled, layout.leftPanelWidth, app.focus.focusMode)
      ctx.onCleanup {
        w.setFrame(frame, display: true)
        if app.focus.focusMode != focus { app.setFocusMode(focus) }
        if layout.leftPanelFloatingEnabled != floating { layout.leftPanelFloatingEnabled = floating }
        if layout.leftPanelWidth != sidebarWidth { layout.leftPanelWidth = sidebarWidth }
      }
      let page = try await LagPage.red(ctx, d, w, "Smallest")
      let ws = try ctx.unwrap(app.library.workspaces.first { $0.tabs.contains { d.e2eBrowser(tabID: $0.id.uuidString)?.view === page } },
                              "the page's workspace")

      let layouts: [Layout] = [
        Layout(name: "one page") {
          if app.rightPanel.showing { app.effects.setSplitScreen(open: false) }
        },
        Layout(name: "side panel") {
          app.rightPanel.sideViewType = .home
          if !app.rightPanel.showing { app.rightPanel.showing = true }
          try await ctx.waitUntil("the side panel shows", timeout: 5) { app.rightPanel.showing }
        },
        Layout(name: "split screen") {
          _ = try ctx.unwrap(app.actions.createTab(in: ws, url: try ctx.fixture("/nav/c.html"), switchToTab: true,
                                                   displayInSideView: true), "side page")
          try await ctx.waitUntil("the split screen shows", timeout: 10) { app.rightPanel.showing }
        },
        // Focus mode left in a small window gives the docked sidebar back, beside the split screen: the least room the
        // main page gets.
        Layout(name: "split screen, sidebar docked") {
          let restore = LagLayout.dock(app)
          ctx.onCleanup { restore() }
          app.setFocusMode(true)
          await ctx.sleep(0.8)
          w.setFrame(NSRect(origin: w.frame.origin, size: Metrics.windowMinSize), display: true)
          await ctx.sleep(0.4)
          app.setFocusMode(false)
          await ctx.sleep(0.8)
          ctx.log("sidebar docked: \(!app.layout.leftPanelFloatingEnabled), small window: \(app.layout.isSmallWindow)")
        },
      ]

      for layout in layouts {
        if layout.name != "split screen, sidebar docked" { w.setFrame(frame, display: true) }
        try await layout.set()
        await ctx.sleep(0.8)
        let drag = await WindowMinimumDrag.run(ctx, w)
        let card = page.superview.map { $0.convert($0.bounds, to: nil) } ?? .zero
        ctx.log(String(format: "%@: window %.0f × %.0f, page card %.0f × %.0f", layout.name, drag.size.width,
                       drag.size.height, card.width, card.height))
        ctx.expect(drag.started, "\(layout.name): a live resize ran")
        ctx.expect(abs(drag.size.width - Metrics.windowMinSize.width) <= 1 && abs(drag.size.height - Metrics.windowMinSize.height) <= 1,
                   "\(layout.name): the window stops at its minimum", String(format: "%.0f × %.0f pt", drag.size.width, drag.size.height))
        ctx.expect(drag.bad.isEmpty, "\(layout.name): no view laid out at an infinite place", drag.bad.joined(separator: "; "))
      }

      // AppleScript's `set bounds` (AppKit's own setter takes any size, 120 × 90 here): the window's setter as the script
      // command reaches it, in this process. Read at once: background mode puts a window moved off its screen back on it.
      w.setFrame(frame, display: true)
      await ctx.sleep(0.3)
      let scriptWindow = try ctx.unwrap(ScriptWindow.all().first { $0.uniqueID == "\(w.windowNumber)" }, "the window as AppleScript has it")
      scriptWindow.boundsAsQDRect = [Int16(100), 100, 190, 220].withUnsafeBytes { Data($0) }   // top, left, bottom, right
      let scripted = w.contentRect(forFrameRect: w.frame).size
      let top = (NSScreen.screens.first?.frame.maxY ?? 0) - w.frame.maxY
      ctx.log(String(format: "set bounds to {100, 100, 220, 190}: window %.0f × %.0f, top-left %.0f, %.0f", scripted.width,
                     scripted.height, w.frame.minX, top))
      ctx.expect(abs(scripted.width - Metrics.windowMinSize.width) <= 1 && abs(scripted.height - Metrics.windowMinSize.height) <= 1,
                 "set bounds: the window takes its minimum, not 120 × 90", String(format: "%.0f × %.0f pt", scripted.width, scripted.height))
      ctx.expect(abs(w.frame.minX - 100) <= 1 && abs(top - 100) <= 1, "set bounds: its top-left corner where the script put it",
                 String(format: "%.0f, %.0f", w.frame.minX, top))

      // How the shell looks at the minimum: one page, the sidebar docked at its default width (a capture to look at).
      if app.rightPanel.showing { app.effects.setSplitScreen(open: false) }
      w.setFrame(NSRect(origin: frame.origin, size: w.frameRect(forContentRect: NSRect(origin: .zero, size: Metrics.windowMinSize)).size),
                 display: true)
      await ctx.sleep(0.5)
      let restore = LagLayout.dock(app)
      ctx.onCleanup { restore() }
      let width = app.layout.leftPanelWidth
      app.layout.leftPanelWidth = LayoutState.defaultLeftPanelWidth
      ctx.onCleanup { app.layout.leftPanelWidth = width }
      await ctx.sleep(1.2)
      let card = page.superview.map { $0.convert($0.bounds, to: nil) } ?? .zero
      let inner = w.contentRect(forFrameRect: w.frame).size
      ctx.log(String(format: "at its minimum, sidebar docked %.0f pt: window %.0f × %.0f, page card %.0f × %.0f at %.0f, %.0f",
                     app.layout.leftPanelWidth, inner.width, inner.height, card.width, card.height,
                     card.minX, card.minY))
      ctx.capture(w, "window at its minimum, sidebar docked")
      w.setFrame(frame, display: true)
    }

    s.test("window: a mini-window dragged to its smallest stops at 400 × 400 pt and stays laid out",
           timeout: 60, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      // Its row is clicked: the sidebar shown, whatever a window made small before left it as.
      let restore = LagLayout.dock(app)
      ctx.onCleanup { restore() }
      await ctx.sleep(0.5)
      let ids = try await ctx.workspace(d, "Smallest mini", tree: [("t", [])], urls: [try ctx.fixture("/theme/none.html")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      _ = try await ctx.readyBrowser(d, w, tabID, fixtureReady: false)
      await d.e2eOpenMiniWindow(tabID: tabID)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: tabID) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tabID), "mini-window")
      ctx.env.registerOwnWindow(mini)
      ctx.onCleanup {
        if let tab = app.library.workspaces.lazy.flatMap(\.tabs).first(where: { $0.id.uuidString == tabID }) {
          app.effects.returnFromMiniWindow(tab)
        }
      }
      await ctx.sleep(0.8)
      let drag = await WindowMinimumDrag.run(ctx, mini)
      ctx.log(String(format: "mini-window %.0f × %.0f", drag.size.width, drag.size.height))
      ctx.expect(drag.started, "a live resize ran")
      ctx.expect(abs(drag.size.width - Metrics.miniWindowMin.width) <= 1 && abs(drag.size.height - Metrics.miniWindowMin.height) <= 1,
                 "the mini-window stops at its minimum", String(format: "%.0f × %.0f pt", drag.size.width, drag.size.height))
      ctx.expect(drag.bad.isEmpty, "no view laid out at an infinite place", drag.bad.joined(separator: "; "))
    }
  }
}

/// A window's corner dragged past its own size both ways, every view in it checked on each run-loop pass
/// (`WindowLayoutScan`).
@MainActor enum WindowMinimumDrag {
  struct Result { var started: Bool; var size: CGSize; var bad: [String] }

  static func run(_ ctx: E2EContext, _ w: NSWindow) async -> Result {
    let frame = w.frame
    var started = false
    let bad = await WindowLayoutScan.during(w) {
      started = await LagInput.dragCorner(of: w, dx: -frame.width, dy: frame.height)
      await ctx.sleep(0.8)   // the live resize's settle pass
    }
    return Result(started: started, size: w.contentRect(forFrameRect: w.frame).size, bad: bad)
  }
}
