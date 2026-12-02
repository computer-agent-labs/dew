#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The page list's first frames after a relaunch whose list rests scrolled, its section's line (Tidy, Clear) and New Page
/// stuck on its top edge (scripts/run-e2e.sh sidebar-stuck-relaunch: a seed launch, then three more on its profile). An
/// update relaunch left the pages drawn under the stuck copy, New Page over a page and Clear over the one above it, until
/// a scroll. Each relaunch reads the list at its window's first frame and a second later, untouched:
/// the stuck copy is a fresh reading's and the pages under it are hidden (`drawnMismatches`).
extension UISuites {
  func sidebarStuckRelaunchSuites() -> [E2ESuite] {
    var suites = [E2ESuite("sidebar-stuck-relaunch-seed", explicitOnly: true) { s in
      s.summary = "Sidebar stuck relaunch, seed: a docked sidebar in a narrow window, a long workspace whose page in front is low."
      addSidebarStuckRelaunchSeed(s)
    }]
    for n in 1...3 {
      suites.append(E2ESuite("sidebar-stuck-relaunch-\(n)", explicitOnly: true) { s in
        s.summary = "Sidebar stuck relaunch \(n): the list's stuck line and New Page hide the pages under them from the first frame."
        addSidebarStuckRelaunchVerify(s, launch: n)
      })
    }
    return suites
  }

  private func addSidebarStuckRelaunchSeed(_ s: E2ESuite) {
    s.test("sidebar stuck relaunch: seed a long workspace scrolled to its page in front", timeout: 90,
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((d as? E2EShellAdapter)?.app, "app")
      let windows = try ctx.unwrap(app.services.windows, "windows")
      // The Locked section (Classic sidebar off, stored: the relaunches have it too), as users have it.
      app.preferences.classicSidebar = false
      let visible = try ctx.unwrap(w.screen ?? NSScreen.main, "a screen").visibleFrame
      // Narrow, just above the small-window width (which floats the sidebar), sidebar docked.
      let frame = NSRect(x: visible.minX + 40, y: visible.minY + 40, width: LayoutState.smallWindowWidthThreshold + 60,
                         height: min(640, visible.height - 80)).integral
      w.setFrame(frame, display: true)
      try await ctx.waitUntil("the window is at its frame", timeout: 3) { w.frame == frame }
      app.layout.leftPanelFloatingEnabled = false
      app.layout.showLeftPanel = true
      let workspace = app.actions.createWorkspace(title: "Check out", icon: "👀", goTo: true)
      try await ctx.waitUntil("the workspace is current", timeout: 3) { app.currentWorkspace === workspace }
      let urls = try (1...30).map { try ctx.fixture("/tab", ["n": "stuck\($0)"]) }
      let ids = await d.e2eCreateTabs(urls: urls, parents: Array(repeating: nil, count: urls.count),
                                      workspaceID: workspace.id.uuidString)
      try ctx.require(ids.count == urls.count, "made \(urls.count) pages", "\(ids.count)")
      for extra in ctx.order(d, workspace.id.uuidString) where !ids.contains(extra) { await d.e2eCloseTab(id: extra) }
      // The page in front low in the list: the list rests scrolled to it, its line and New Page stuck on top.
      let front = try ctx.unwrap(ids[safeIndex: 24], "a page low in the list")
      await d.e2eSelectTab(id: front)
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let container = try ctx.unwrap(list.container, "list container")
      try await ctx.waitUntil("the list shows the workspace scrolled, its line stuck on top", timeout: 5) {
        list.listedWorkspaceID == workspace.id && container.main.label != nil
      }
      await ctx.sleep(0.5)
      Self.logStuckList(ctx, list, "seed")
      ctx.capture(w, "stuck-relaunch-seed")
      ctx.expectEqual(Self.drawnMismatches(list), [], "seed: what the list draws is what it reads")
      windows.saveWindows()
      try ctx.persistExpected(["stuckWorkspace": workspace.id.uuidString, "stuckFront": front])
    }
  }

  private func addSidebarStuckRelaunchVerify(_ s: E2ESuite, launch n: Int) {
    s.test("sidebar stuck relaunch \(n): the stuck line and New Page hide the pages under them from the first frame, untouched",
           timeout: 60, requires: [.shellDriver]) { ctx in
      let exp = ctx.persistedExpected()
      let wsID = try ctx.unwrap(exp["stuckWorkspace"].flatMap(UUID.init(uuidString:)),
                                "seed's workspace (did sidebar-stuck-relaunch-seed run on this profile?)")
      // Before `ctx.shell()` brings the window forward: the list as the launch left it.
      let adapter = try ctx.unwrap(E2EDrivers.shell as? E2EShellAdapter, "shell adapter")
      await adapter.e2eWaitUntilReady()
      let app = try ctx.unwrap(adapter.app, "app")
      let window = try ctx.unwrap(app.window as? MainWindow, "the main window")
      try await ctx.waitUntil("the window has drawn its first frame", timeout: 10) { window.firstFrameCommitted }
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      Self.logStuckList(ctx, list, "first frame")
      ctx.capture(window, "stuck-relaunch-\(n)-first")
      ctx.expectEqual(app.currentWorkspace?.id, wsID, "the seed's workspace is current")
      ctx.expectEqual(app.currentWorkspace?.activeTab?.id.uuidString, exp["stuckFront"], "its page in front is the seed's")
      let first = Self.drawnMismatches(list)
      await ctx.sleep(1.0)   // untouched since the launch, as after a real relaunch
      Self.logStuckList(ctx, list, "a second later")
      ctx.capture(window, "stuck-relaunch-\(n)-settled")
      ctx.expect(list.container?.main.label != nil, "the list rests scrolled to its page in front, its line stuck on top")
      ctx.expectEqual(first, [], "first frame: what the list draws is what it reads")
      ctx.expectEqual(Self.drawnMismatches(list), [], "a second later: what the list draws is what it reads")
    }
  }

  /// The list's scroll, stuck copy, pinned row and page mask (no titles or addresses).
  @MainActor static func logStuckList(_ ctx: E2EContext, _ list: TabListController, _ what: String) {
    guard let container = list.container else { return ctx.log("\(what): no list container") }
    let scroll = container.scroll
    let mask = scroll.layer?.mask as? CAGradientLayer
    let maskInfo = mask.map { m in
      "frame \(NSStringFromRect(m.frame)) start \(m.startPoint.y) end \(m.endPoint.y) stops \((m.locations ?? []).map { String(format: "%.3f", $0.doubleValue) }.joined(separator: ","))"
    } ?? "none"
    ctx.log("\(what): list \(NSStringFromRect(container.frame)) scroll \(NSStringFromRect(scroll.frame)) offset \(scroll.contentView.bounds.minY), " +
            "label \(container.main.label.map { "\($0.top)/\($0.height)" } ?? "nil"), pin \(container.sticky.map { "\($0.top)/\($0.height)" } ?? "nil"), " +
            "layer flipped \(scroll.layer?.contentsAreFlipped() ?? false) geometryFlipped \(scroll.layer?.isGeometryFlipped ?? false), mask \(maskInfo)")
  }
}
