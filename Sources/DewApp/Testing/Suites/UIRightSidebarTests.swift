#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The sidebar on the right (Settings › General "Sidebar position", `SidebarPlacement.right`): the left sidebar's
/// mirror image. Docked, its column ends at the window's right edge with the
/// workspace tiles on that edge and the page card beside it; its buttons head the column, the stoplights stay at the
/// window's top left. Split screen opens between the page and the sidebar, the side card ending where the column
/// starts. Hidden, it waits past the window's right edge; floating, its panel comes over the page from there.
extension UISuites {
  func addRightSidebarTests(_ s: E2ESuite) {
    s.test("sidebar on the right: docked beside the page, split screen between them, hidden past the right edge, floating from it",
           timeout: 90, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let layout = app.layout
      let panel = app.rightPanel
      let (floating, shown, wasShowing) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel, panel.showing)
      let placement = app.sidebarPlacement
      ctx.onCleanup {
        if panel.showing != wasShowing { app.toggleSplitScreen() }
        app.setLeftPanel(showing: shown, floating: floating)
        app.sidebarPlacement = placement
      }
      let ids = try await ctx.workspace(d, "Right sidebar", tree: [("main", [])], urls: [try ctx.fixture("/nav/a.html")])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      await d.e2eSelectWorkspace(id: ids.ws)
      let mainID = try ctx.unwrap(ids["main"], "main page")
      let browser = try await ctx.readyBrowser(d, w, mainID)
      let width = try ctx.unwrap(w.contentView, "content view").bounds.width
      let height = try ctx.unwrap(w.contentView, "content view").bounds.height

      @MainActor func card() -> NSRect? { browser.view.superview.map { $0.convert($0.bounds, to: nil) } }
      @MainActor func sidebar() -> NSRect? { E2EViewFrames.frame("sidebar", in: w, pastLeftEdge: true) }
      func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) <= 1.5 }

      // Docked and shown, on the left first: the card starts after the column.
      app.setLeftPanel(showing: true, floating: false)
      app.sidebarPlacement = .left
      await ctx.sleep(0.8)
      let sidebarWidth = layout.savedLeftPanelWidth
      let leftCard = try ctx.unwrap(card(), "page card, sidebar on the left")
      ctx.expect(near(leftCard.minX, sidebarWidth + ShellGeometry.cardOutlineInset), "left: the card starts after the column",
                 NSStringFromRect(leftCard))

      // Moved to the right: the column ends at the window's right edge, the card starts at the margin and ends at it.
      app.sidebarPlacement = .right
      ctx.expect(layout.sidebarOnRight, "the window's layout follows the setting")
      try await ctx.waitUntil("the docked column is on the right", timeout: 3) {
        guard let f = sidebar() else { return false }
        return near(f.maxX, width) && near(f.minX, width - sidebarWidth)
      }
      let rightCard = try ctx.unwrap(card(), "page card, sidebar on the right")
      ctx.expect(near(rightCard.minX, ShellGeometry.margin + ShellGeometry.cardOutlineInset), "right: the card starts at the margin",
                 NSStringFromRect(rightCard))
      ctx.expect(near(rightCard.maxX, width - sidebarWidth - ShellGeometry.cardOutlineInset), "right: the card ends at the column",
                 NSStringFromRect(rightCard))
      ctx.expect(near(rightCard.width, leftCard.width), "the card keeps its width", "\(leftCard.width) → \(rightCard.width)")
      // The toggle heads the column; the workspace tiles are on the window's edge, to the right of the page list.
      let toggle = try ctx.unwrap(E2EViewFrames.frame("topbar.sidebarToggle", in: w), "sidebar toggle")
      ctx.expect(toggle.minX > width - sidebarWidth, "the sidebar's toggle heads its column", NSStringFromRect(toggle))
      if !app.workspaceRow.isOn {
        let column = try ctx.unwrap(E2EViewFrames.frame("sidebar.workspaceColumn", in: w), "workspace column")
        let title = try ctx.unwrap(E2EViewFrames.frame("sidebar.workspaceTitle", in: w), "workspace title")
        ctx.expect(column.minX > title.maxX - 0.5 && column.maxX > width - Metrics.workspaceTilePitch - ShellGeometry.margin - 4,
                   "the workspace tiles are on the window's outer edge, the page list beside the page",
                   "tiles \(NSStringFromRect(column)), title \(NSStringFromRect(title))")
      }

      // Split screen: page, side page, then the column.
      let side = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/nav/c.html"), switchToTab: true,
                                                      displayInSideView: true), "side page")
      try await ctx.waitUntil("the split screen shows the side page", timeout: 10) {
        panel.showing && d.e2eBrowser(tabID: side.id.uuidString)?.view.window === w
      }
      await ctx.sleep(0.8)
      let sideBrowser = try ctx.unwrap(d.e2eBrowser(tabID: side.id.uuidString), "side page's browser")
      let sideCard = try ctx.unwrap(sideBrowser.view.superview.map { $0.convert($0.bounds, to: nil) }, "side card")
      let mainCard = try ctx.unwrap(card(), "main card in split screen")
      ctx.expect(mainCard.maxX < sideCard.minX, "the side page is right of the main page",
                 "main \(NSStringFromRect(mainCard)), side \(NSStringFromRect(sideCard))")
      ctx.expect(sideCard.maxX <= width - sidebarWidth + 0.5, "the side card ends where the column starts", NSStringFromRect(sideCard))
      app.toggleSplitScreen()
      try await ctx.waitUntil("the split screen closes", timeout: 5) { !panel.showing }
      await ctx.sleep(0.6)

      // Hidden: past the window's right edge (still mounted), the card across the window.
      app.setLeftPanel(showing: false, floating: true)
      try await ctx.waitUntil("hidden past the right edge", timeout: 3) { sidebar().map { $0.minX >= width } ?? false }
      ctx.expect(E2EViewFrames.frame("sidebar", in: w) == nil, "a hidden right sidebar isn't on screen to the anchors")
      // The card widens on the same motion: settled once it reaches the margin.
      try await ctx.waitUntil("hidden: the card reaches the margin", timeout: 3) {
        card().map { near($0.maxX, width - ShellGeometry.margin - ShellGeometry.cardOutlineInset) } ?? false
      }
      await ctx.sleep(0.3)
      let hiddenCard = try ctx.unwrap(card(), "page card, sidebar hidden")

      // Floating: revealed (by the right edge when the window is key, as the edge would otherwise), a panel over the page
      // 4 pt in from the right edge; the card doesn't move.
      if w.isKeyWindow {
        for _ in 0..<3 where !layout.showLeftPanel {
          await E2EInput.hover(to: NSPoint(x: width - 0.5, y: height / 2), in: w)
          await ctx.sleep(0.12)
        }
        try await ctx.waitUntil("the right edge reveals the sidebar", timeout: 2) { layout.showLeftPanel }
      } else {
        ctx.log("revealed as the edge hover does (background run: the window isn't key)")
        withAppAnimation(.fastSnap) { layout.showLeftPanel = true }
      }
      try await ctx.waitUntil("the panel is in", timeout: 3) {
        sidebar().map { near($0.maxX, width - ShellGeometry.floatingSidebarInset) } ?? false
      }
      let floatingCard = try ctx.unwrap(card(), "page card under the panel")
      ctx.expect(floatingCard == hiddenCard, "the panel lies over the page; the card doesn't move",
                 "\(NSStringFromRect(hiddenCard)) → \(NSStringFromRect(floatingCard))")
    }
  }
}
