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
    // In front: the drag from the right column starts from a press in the key window (the row never starts one from the
    // press that makes its window key, and a background run's window never is), and the title's click and the edge's
    // reveal below run too.
    s.test("sidebar on the right: docked beside the page, split screen between them, hidden past the right edge, floating from it",
           timeout: 90, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.classicSidebarSwitchShown()
      try await ctx.env.ensureForeground(w)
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
      let ids = try await ctx.workspace(d, "Right sidebar", tree: [("main", []), ("other", [])],
                                        urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html")])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      await d.e2eSelectWorkspace(id: ids.ws)
      let mainID = try ctx.unwrap(ids["main"], "main page")
      if let main = workspace.tabs.first(where: { $0.id.uuidString == mainID }) { app.actions.goToTab(main) }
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
      // The page's title takes its click with the column's buttons heading the right end (their segment spans the bar).
      try await ctx.env.ensureForeground(w)
      if w.isKeyWindow, let title = E2EViewFrames.frame("topbar.title.\(mainID)", in: w) {
        let open = app.openCommandBar
        var asked: [UUID] = []
        app.openCommandBar = { request in if case .editURL(let id) = request.mode { asked.append(id) } }
        await E2EInput.click(at: NSPoint(x: title.midX, y: title.midY), in: w)
        try await ctx.waitUntil("a click on the page's title edits its address", timeout: 3) { asked.map(\.uuidString) == [mainID] }
        app.openCommandBar = open
      } else {
        ctx.log("the title's click isn't checked: \(w.isKeyWindow ? "no title" : "a background run's window isn't key")")
      }
      if !app.workspaceRow.isOn {
        let column = try ctx.unwrap(E2EViewFrames.frame("sidebar.workspaceColumn", in: w), "workspace column")
        let title = try ctx.unwrap(E2EViewFrames.frame("sidebar.workspaceTitle", in: w), "workspace title")
        ctx.expect(column.minX > title.maxX - 0.5 && column.maxX > width - Metrics.workspaceTilePitch - ShellGeometry.margin - 4,
                   "the workspace tiles are on the window's outer edge, the page list beside the page",
                   "tiles \(NSStringFromRect(column)), title \(NSStringFromRect(title))")
      }

      // The other workspace layout (the row, or the column): still docked on the right, beside the page.
      let rowWas = app.preferences.enableWorkspaceRow
      ctx.onCleanup {
        app.preferences.enableWorkspaceRow = rowWas
        app.workspaceRowSettingChanged()
      }
      app.preferences.enableWorkspaceRow = !rowWas
      app.workspaceRowSettingChanged()
      await ctx.sleep(0.8)
      let otherLayout = try ctx.unwrap(sidebar(), "sidebar in the other workspace layout")
      let otherTitle = try ctx.unwrap(E2EViewFrames.frame("sidebar.workspaceTitle", in: w), "workspace title, other layout")
      ctx.expect(near(otherLayout.maxX, width) && otherTitle.minX > width - sidebarWidth,
                 "\(app.workspaceRow.isOn ? "the workspace row" : "the workspace column"): the column on the right, its title in it",
                 "sidebar \(NSStringFromRect(otherLayout)), title \(NSStringFromRect(otherTitle))")
      app.preferences.enableWorkspaceRow = rowWas
      app.workspaceRowSettingChanged()
      await ctx.sleep(0.6)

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
      // The sidebar hidden and shown again with the side page up: the side card moves with the main card's edge, the
      // gutter between them the same at every pass of the main thread (moved by SwiftUI in a host of its own, it set off
      // a frame or more after the main card: overlapping it closing, leaving a hole opening). Where each view is, as
      // set this pass (frames and translations, not what Core Animation still shows).
      @MainActor func setX(_ view: NSView) -> CGFloat {
        var x = view.convert(view.bounds, to: nil).minX
        var up = view.superview
        while let v = up {
          x += v.layer?.sublayerTransform.m41 ?? 0
          up = v.superview
        }
        return x
      }
      let restGap = sideCard.minX - mainCard.maxX
      let worst = RightSidebarGutterTally()
      let watch = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.allActivities.rawValue, true, 0) { _, _ in
        MainActor.assumeIsolated {
          guard let main = browser.view.superview, let side = sideBrowser.view.superview, side.window === w else { return }
          worst.passes += 1
          let gap = setX(side) - main.convert(main.bounds, to: nil).maxX
          if abs(gap - restGap) > worst.off {
            worst.off = abs(gap - restGap)
            worst.at = String(format: "gap %.1f (at rest %.1f), sidebar %@", gap, restGap, layout.showLeftPanel ? "shown" : "hidden")
          }
        }
      }
      CFRunLoopAddObserver(CFRunLoopGetMain(), watch, .commonModes)
      for _ in 0..<2 {
        withAppAnimation(.fastSnap) { layout.toggleLeftPanel(focusMode: app.focus.focusMode) }
        await ctx.sleep(0.6)
      }
      CFRunLoopRemoveObserver(CFRunLoopGetMain(), watch, .commonModes)
      ctx.expect(layout.showLeftPanel && layout.sidebarVisible, "the sidebar is back")
      ctx.expect(worst.off <= 1.5, "the side card keeps its gutter beside the main card as the sidebar hides and shows",
                 "\(worst.passes) passes, worst \(worst.at)")
      // The sidebar's buttons still head its column, the toggle on the outer edge (what's under the pointer there logged).
      if let toggle = E2EViewFrames.frame("topbar.sidebarToggle", in: w), let content = w.contentView {
        let hit = content.superview?.hitTest(NSPoint(x: toggle.midX, y: toggle.midY))
        ctx.log("split: toggle \(NSStringFromRect(toggle)), hit \(hit.map { "\(type(of: $0))" } ?? "none")")
        ctx.expect(toggle.minX > width - sidebarWidth, "in split screen the sidebar's toggle heads its column", NSStringFromRect(toggle))
      } else {
        ctx.expect(false, "in split screen the sidebar's toggle is on screen")
      }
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

      // Customize Buttons with the sidebar hidden: its buttons end the right-hand cluster; their drop area and the top
      // bar's don't meet.
      // (The pointer off the edge first: in a key window the edge revealed it, and left there it would again.)
      await E2EInput.hover(to: NSPoint(x: width / 2, y: height / 2), in: w)
      app.setLeftPanel(showing: false, floating: true)
      await ctx.sleep(0.6)
      ctx.log("before Customize Buttons: shown \(layout.showLeftPanel), visible \(layout.sidebarVisible)")
      app.customizeButtons()
      try await ctx.waitUntil("customizing", timeout: 3) { app.buttonEditing.isEditing && app.buttonEditing.barFrames[.sidebar] != nil }
      await ctx.sleep(0.5)
      let frames = app.buttonEditing.barFrames
      if let sidebarRow = frames[.sidebar] {
        for (place, frame) in frames where place != .sidebar {
          ctx.expect(!frame.intersects(sidebarRow), "the sidebar's drop area and the \(place.rawValue)'s don't meet",
                     "\(NSStringFromRect(sidebarRow)) / \(NSStringFromRect(frame))")
        }
        ctx.expect(sidebarRow.midX > width / 2, "the sidebar's buttons are at the right end", NSStringFromRect(sidebarRow))
      }
      app.buttonEditing.done(refocus: false)
      try await ctx.waitUntil("done customizing", timeout: 3) { !app.buttonEditing.isEditing }

      // Drag-to-split: a page dragged from the docked right column onto the page opens it in split screen, between the page
      // and the sidebar.
      app.setLeftPanel(showing: true, floating: false)
      await ctx.sleep(0.6)
      let otherID = try ctx.unwrap(ids["other"], "other page")
      let other = try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == otherID }, "other page")
      let row = try ctx.unwrap(await ctx.rowFrame(d, otherID), "other page's row")
      ctx.expect(row.minX > width - sidebarWidth, "its row is in the right column", NSStringFromRect(row))
      let gesture = await E2EDragGesture.begin(at: NSPoint(x: row.midX, y: row.midY), in: w)
      await gesture.move(to: NSPoint(x: row.midX - 60, y: row.midY), duration: 0.2)
      try await ctx.waitUntil("the drop target opens over the page", timeout: 3) { panel.showHover }
      await gesture.move(to: NSPoint(x: width - sidebarWidth - 120, y: height / 2), duration: 0.3)
      await ctx.sleep(0.3)
      await gesture.release()
      try await ctx.waitUntil("dropped there, it's the side page", timeout: 5) { panel.showing && !panel.showHover && other.displayInSideView }
      await ctx.sleep(0.6)
      if let sideView = d.e2eBrowser(tabID: otherID)?.view.superview {
        let f = sideView.convert(sideView.bounds, to: nil)
        ctx.expect(f.maxX <= width - sidebarWidth + 0.5, "the side card ends where the column starts", NSStringFromRect(f))
      }
      app.toggleSplitScreen()
      try await ctx.waitUntil("the split screen closes", timeout: 5) { !panel.showing }

      // A second window, its sidebar hidden, and the setting changed back and forth: each window's sidebar moves sides,
      // the hidden one past its new edge.
      if let second = app.services.windows.openNewWindow(presentsSearch: false), let w2 = second.window {
        ctx.onCleanup { w2.performClose(nil) }
        await ctx.sleep(1.0)
        second.setLeftPanel(showing: false, floating: true)
        await ctx.sleep(0.6)
        app.sidebarPlacement = .left
        ctx.expect(!second.layout.sidebarOnRight, "the second window's sidebar went left too")
        app.sidebarPlacement = .right
        ctx.expect(second.layout.sidebarOnRight, "and right again")
        await ctx.sleep(0.6)
        let hidden2 = E2EViewFrames.frame("sidebar", in: w2, pastLeftEdge: true)
        let w2Width = w2.contentView?.bounds.width ?? 0
        ctx.expect(hidden2.map { $0.minX >= w2Width } ?? false, "its hidden sidebar waits past the right edge",
                   hidden2.map(NSStringFromRect) ?? "none")
        w2.performClose(nil)
        await ctx.sleep(0.6)
      } else {
        ctx.log("no second window (could not open one)")
      }

      // A small window: the sidebar floats, hidden past the right edge, and docks again once wide.
      let frameBefore = w.frame
      ctx.onCleanup { w.setFrame(frameBefore, display: true) }
      w.setFrame(NSRect(x: frameBefore.minX, y: frameBefore.minY, width: 900, height: frameBefore.height), display: true)
      try await ctx.waitUntil("a small window floats it", timeout: 3) { layout.isSmallWindow && layout.leftPanelFloatingEnabled }
      let smallWidth = try ctx.unwrap(w.contentView, "content view").bounds.width
      try await ctx.waitUntil("hidden past the right edge", timeout: 3) { sidebar().map { $0.minX >= smallWidth } ?? false }
      w.setFrame(frameBefore, display: true)
      try await ctx.waitUntil("wide again, it docks on the right", timeout: 3) {
        !layout.leftPanelFloatingEnabled && (sidebar().map { near($0.maxX, width) } ?? false)
      }
    }
  }
}

/// The side card's gutter as the sidebar hides and shows (`addRightSidebarTests`): the worst pass off its gutter at rest.
@MainActor private final class RightSidebarGutterTally {
  var off: CGFloat = 0
  var at = ""
  var passes = 0
}
