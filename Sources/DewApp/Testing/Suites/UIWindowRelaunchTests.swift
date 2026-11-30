#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Window frames across relaunches on one profile (scripts/run-e2e.sh window-relaunch: a seed launch, then three more).
/// The seed leaves two windows on two workspaces, the first active at frame A, the other behind at a larger frame B (as a
/// profile with a second, bigger window keeps them). Each relaunch then reads, before anything else touches the windows:
/// every window's frame, which one is key and the active one, the saved `mainWindowFrame`, and `dew ui state`'s frames
/// (the active window's content view, `DewCommands.layout`'s input). The windows come back where they were, every launch
/// (no drift), the active one is the key one, and the shell is laid out for the window it is in.
extension UISuites {
  /// The seed and the relaunches (explicit only).
  func windowRelaunchSuites() -> [E2ESuite] {
    var suites = [E2ESuite("window-relaunch-seed", explicitOnly: true) { s in
      s.summary = "Window relaunch, seed: two windows on two workspaces, the first active at A, the other behind at a larger B."
      addWindowRelaunchSeed(s)
    }]
    for n in 1...3 {
      suites.append(E2ESuite("window-relaunch-\(n)", explicitOnly: true) { s in
        s.summary = "Window relaunch \(n): the windows are back at A and B, the active one key, the shell laid out for its window."
        addWindowRelaunchVerify(s, launch: n)
      })
    }
    for (phase, name) in ["resize", "collapse", "reopen"].enumerated() {
      suites.append(E2ESuite("sidebar-relaunch-\(name)", explicitOnly: true) { s in
        s.test("sidebar width through a normal quit: \(name)", requires: [.shellDriver, .foreground]) { ctx in
          let (driver, window) = try await ctx.shell()
          let app = try ctx.unwrap((driver as? E2EShellAdapter)?.app, "app")
          let windows = try ctx.unwrap(app.services.windows, "windows")
          ctx.expectEqual(windows.open.count, 1, "one browser window is open")
          let target: CGFloat = 255
          switch phase {
          case 0:
            let screen = try ctx.unwrap(window.screen ?? NSScreen.main, "screen")
            var frame = window.frame
            frame.size.width = max(frame.width, LayoutState.smallWindowWidthThreshold + 50)
            frame.origin.x = max(screen.visibleFrame.minX, min(frame.origin.x, screen.visibleFrame.maxX - frame.width))
            window.setFrame(frame, display: true)
            if app.layout.leftPanelFloatingEnabled {
              await E2EInput.press(.leftArrow, modifiers: .command, in: window)
            }
            try await Self.dragSidebar(in: window, by: target - app.layout.leftPanelWidth, ctx: ctx)
            ctx.expect(abs(app.layout.leftPanelWidth - target) < 1, "the divider commits a 255 pt width", "\(app.layout.leftPanelWidth)")
          case 1:
            ctx.expect(abs(app.layout.leftPanelWidth - target) < 1, "the docked sidebar comes back at 255 pt", "\(app.layout.leftPanelWidth)")
            try await Self.expectSidebarFrame(width: target, in: window, ctx: ctx)
            try await Self.dragSidebar(in: window, by: -120, ctx: ctx)
            ctx.expect(!app.layout.showLeftPanel, "dragging below the minimum collapses the sidebar")
          default:
            ctx.expect(!app.layout.showLeftPanel, "the sidebar is still collapsed at launch")
            await E2EInput.press(.leftArrow, modifiers: .command, in: window)
            ctx.expect(abs(app.layout.leftPanelWidth - target) < 1, "the sidebar reopens at 255 pt", "\(app.layout.leftPanelWidth)")
            try await Self.expectSidebarFrame(width: target, in: window, ctx: ctx)
          }
          ctx.log("\(name): window \(app.windowID), visible width \(app.layout.leftPanelWidth), saved width \(app.layout.savedLeftPanelWidth)")
          // Closing the only window and pressing ⌘Q go through different shutdown paths.
          ctx.runner.requestRealQuit(phase == 0 ? .closeLight : .commandQ)
        }
      })
    }
    return suites
  }

  @MainActor
  private static func expectSidebarFrame(width: CGFloat, in window: NSWindow, ctx: E2EContext) async throws {
    try await ctx.waitUntil("the visible divider is at \(width) pt", timeout: 3) {
      E2EViewFrames.frame("sidebar.divider", in: window).map { abs($0.midX - width) < 1 && $0.height > 200 } == true
    }
  }

  @MainActor
  private static func dragSidebar(in window: NSWindow, by dx: CGFloat, ctx: E2EContext) async throws {
    try await ctx.waitUntil("the docked sidebar divider is on screen", timeout: 3) {
      E2EViewFrames.frame("sidebar.divider", in: window).map { $0.height > 200 } == true
    }
    let divider = try ctx.unwrap(E2EViewFrames.frame("sidebar.divider", in: window), "sidebar divider")
    let start = NSPoint(x: divider.minX + 2, y: divider.midY)
    await E2EInput.hover(to: start, in: window)
    await E2EInput.drag(from: start, to: NSPoint(x: start.x + dx, y: start.y), in: window)
  }

  /// The sidebar widths the seed resizes the two windows to (neither the default 315 nor a limit).
  static let relaunchSidebarA: CGFloat = 262
  static let relaunchSidebarB: CGFloat = 238

  private func addWindowRelaunchSeed(_ s: E2ESuite) {
    s.test("window relaunch: seed two windows at known frames", timeout: 60, requires: [.shellDriver, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((d as? E2EShellAdapter)?.app, "app")
      let windows = try ctx.unwrap(app.services.windows, "windows")
      let visible = try ctx.unwrap(w.screen ?? NSScreen.main, "a screen").visibleFrame
      // A: smaller, inset; B: nearly the whole screen (a real profile's second window).
      let a = NSRect(x: visible.minX + 60, y: visible.minY + 50, width: (visible.width * 0.7).rounded(),
                     height: (visible.height * 0.75).rounded()).integral
      let b = NSRect(x: visible.minX + 6, y: visible.minY + 6, width: visible.width - 12, height: visible.height - 12).integral
      w.setFrame(a, display: true)
      try await ctx.waitUntil("the first window is at A", timeout: 3) { w.frame == a }
      let workspace = app.actions.createWorkspace(title: "E2E Window Relaunch", icon: "🪟", goTo: false)
      let second = windows.openWindow(showing: workspace, frame: b, makeKey: false)
      let w2 = try ctx.unwrap(second.window, "the second window")
      ctx.env.registerOwnWindow(w2)
      ctx.keptOpenWindows.append(second)  // open at quit: the runner leaves it (`E2ELeftoverWindows`), so the relaunches find it
      try await ctx.waitUntil("the second window is at B", timeout: 3) { w2.frame == b }
      w.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("the first window is the active one", timeout: 3) { windows.active === app }
      // Each window's sidebar resized as the divider leaves it (`TwinSidebarDivider.mouseUp` / `ShellChrome`), the first
      // one's then collapsed: both widths come back at every launch, not the default width,
      // and the collapsed one opens at its own width again.
      app.layout.leftPanelWidth = Self.relaunchSidebarA
      app.layout.showLeftPanel = false
      second.layout.leftPanelWidth = Self.relaunchSidebarB
      windows.saveWindows()
      let saved = app.defaults.string(forKey: MainWindowController.frameKey)
      ctx.expectEqual(saved, NSStringFromRect(a), "mainWindowFrame is A")
      ctx.expectEqual(BrowserWindows.savedWindows(in: app.defaults).map(\.frame), [NSStringFromRect(a), NSStringFromRect(b)],
                      "the saved windows are A (active) then B")
      try ctx.persistExpected(["windowA": NSStringFromRect(a), "windowB": NSStringFromRect(b),
                               "windowBWorkspace": workspace.id.uuidString])
      ctx.log("seed: visible \(NSStringFromRect(visible)) A \(NSStringFromRect(a)) B \(NSStringFromRect(b))")
    }
  }

  private func addWindowRelaunchVerify(_ s: E2ESuite, launch n: Int) {
    s.test("window relaunch \(n): frames back unmoved, the active window key, the shell laid out for its window", timeout: 60,
           requires: [.shellDriver, .foreground]) { ctx in
      let exp = ctx.persistedExpected()
      let a = NSRectFromString(try ctx.unwrap(exp["windowA"], "seed's A (did window-relaunch-seed run on this profile?)"))
      let b = NSRectFromString(try ctx.unwrap(exp["windowB"], "seed's B"))
      // Before `ctx.shell()` brings a window forward: the state the launch left.
      let adapter = try ctx.unwrap(E2EDrivers.shell as? E2EShellAdapter, "shell adapter")
      await adapter.e2eWaitUntilReady()
      let first = try ctx.unwrap(adapter.app, "app")
      let windows = try ctx.unwrap(first.services.windows, "windows")
      try await ctx.waitUntil("both windows are back", timeout: 10) { windows.open.filter { $0.window != nil }.count >= 2 }
      try await ctx.waitUntil("the first window has drawn", timeout: 5) { (first.window as? MainWindow)?.firstFrameCommitted == true }
      await ctx.sleep(1.0)   // as an untimed launch is read: after it settled
      let ordered = NSApp.orderedWindows.compactMap { $0 as? MainWindow }
      var frames: [String: NSRect] = [:]
      for (i, state) in windows.open.enumerated() {
        guard let window = state.window else { continue }
        let content = window.contentView?.bounds.size ?? .zero
        let wanted = window.contentRect(forFrameRect: window.frame).size
        let geo = ShellGeometry(.shell(of: state, windowSize: content))
        let z = ordered.firstIndex { $0 === window }.map(String.init) ?? "-"
        ctx.log("launch \(n) window \(i): frame \(NSStringFromRect(window.frame)) key \(window.isKeyWindow) active \(state.isActiveWindow) "
                + "z \(z) content \(Int(content.width))x\(Int(content.height)) contentRect \(Int(wanted.width))x\(Int(wanted.height)) "
                + "mainCard \(NSStringFromRect(geo.mainCard)) topBar \(NSStringFromRect(geo.topBar)) "
                + "sidebar \(geo.input.sidebarVisible ? NSStringFromRect(geo.sidebar) : "hidden")")
        ctx.expectEqual(content, wanted, "launch \(n) window \(i): its content view is the window's content size")
        ctx.expect(geo.mainCard.maxX <= content.width + 0.5 && geo.mainCard.maxY <= content.height + 0.5,
                   "launch \(n) window \(i): mainCard inside the window", "\(NSStringFromRect(geo.mainCard)) in \(content)")
        frames[state.isActiveWindow ? "active" : "other"] = window.frame
      }
      let active = try ctx.unwrap(windows.active, "the active window")
      ctx.expect(active.window?.isKeyWindow == true, "launch \(n): the active window is the key one")
      for state in windows.open where state.window != nil {
        let wanted = state.isActiveWindow ? Self.relaunchSidebarA : Self.relaunchSidebarB
        ctx.log("launch \(n) \(state.isActiveWindow ? "active" : "other"): sidebar opens at \(state.layout.savedLeftPanelWidth), "
                + "now \(state.layout.leftPanelWidth), floating \(state.layout.leftPanelFloatingEnabled), small \(state.layout.isSmallWindow)")
        ctx.expectEqual(Double(state.layout.savedLeftPanelWidth), Double(wanted),
                        "launch \(n) \(state.isActiveWindow ? "active" : "other") window: the sidebar's width as it was resized")
      }
      // The collapsed sidebar opens again at its own width.
      if !active.layout.showLeftPanel {
        active.layout.showLeftPanel = true
        ctx.expectEqual(Double(active.layout.leftPanelWidth), Double(Self.relaunchSidebarA), "launch \(n): reopened at its width")
        active.layout.showLeftPanel = false
      }
      ctx.expectEqual(frames["active"], a, "launch \(n): the active window is back at A")
      ctx.expectEqual(frames["other"], b, "launch \(n): the other window is back at B")
      ctx.expectEqual(first.defaults.string(forKey: MainWindowController.frameKey), NSStringFromRect(a),
                      "launch \(n): mainWindowFrame is still A")
      ctx.log("launch \(n): mainWindowFrame \(first.defaults.string(forKey: MainWindowController.frameKey) ?? "none") "
              + "browserWindows \(BrowserWindows.savedWindows(in: first.defaults).map(\.frame))")
    }
  }
}
