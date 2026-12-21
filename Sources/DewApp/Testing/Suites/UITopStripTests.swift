#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The sidebar as a strip at the top (Settings › General "Sidebar position" Top, `SidebarPlacement.top`).
/// Docked, it takes the window's top, the page card under it and beside
/// the rail (the workspace column on); a click on a page's pill goes to that page; a folder's pill holds its pages.
/// Hidden, it waits above the window and the card takes the top again; the top edge brings it back as a floating panel
/// that moves nothing.
extension UISuites {
  func addTopStripTests(_ s: E2ESuite) {
    addTopStripWorkspaceDropTests(s)
    s.test("sidebar at the top: a strip above the page, its pills open their pages, hidden above the window, floating from the top edge",
           timeout: 90, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let layout = app.layout
      let (floating, shown) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel)
      let placement = app.sidebarPlacement
      ctx.onCleanup {
        app.setLeftPanel(showing: shown, floating: floating)
        app.sidebarPlacement = placement
      }
      let ids = try await ctx.workspace(d, "Top strip", tree: [("a", []), ("b", []), ("c", [])],
                                        urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html"), try ctx.fixture("/nav/c.html")])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      await d.e2eSelectWorkspace(id: ids.ws)
      let a = try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == ids["a"] }, "page a")
      let b = try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == ids["b"] }, "page b")
      app.actions.goToTab(a)
      let browser = try await ctx.readyBrowser(d, w, ids["a"])
      let content = try ctx.unwrap(w.contentView, "content view")
      let width = content.bounds.width, height = content.bounds.height
      // A folder holding c: one pill for it.
      let folder = try ctx.unwrap(app.actions.createFolder(in: workspace), "folder")
      if let page = workspace.tabs.first(where: { $0.id.uuidString == ids["c"] }) { app.actions.move([page], into: folder) }

      @MainActor func card() -> NSRect? { browser.view.superview.map { $0.convert($0.bounds, to: nil) } }
      @MainActor func strip() -> NSRect? { E2EViewFrames.frame("sidebar", in: w, pastLeftEdge: true) }
      func near(_ x: CGFloat, _ y: CGFloat) -> Bool { abs(x - y) <= 1.5 }

      app.setLeftPanel(showing: true, floating: false)
      app.sidebarPlacement = .top
      // AppKit's y runs up: the strip's top is the window's top.
      try await ctx.waitUntil("the strip is docked at the top", timeout: 3) {
        guard let f = strip() else { return false }
        return near(f.maxY, height) && near(f.height, ShellGeometry.stripHeight) && near(f.width, width)
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("card under strip", timeout: 3) { card() }
      let docked = try ctx.unwrap(card(), "page card under the strip")
      ctx.expect(docked.maxY <= height - ShellGeometry.stripHeight - ShellGeometry.stripCardGap + 0.5, "the page card starts under the strip",
                 NSStringFromRect(docked))
      if !app.workspaceRow.isOn {
        let rail = try ctx.unwrap(E2EViewFrames.frame("sidebar.rail", in: w), "rail")
        ctx.expect(near(rail.minX, 0) && docked.minX >= rail.maxX - 0.5, "the rail on the left, the card beside it",
                   "rail \(NSStringFromRect(rail)), card \(NSStringFromRect(docked))")
      }
      ctx.expect(E2EViewFrames.frame("strip.pill.\(folder.id.uuidString)", in: w) != nil, "the folder has its pill")
      let c = workspace.tabs.first { $0.id.uuidString == ids["c"] }
      ctx.expect(E2EViewFrames.frame("strip.pill.\(c?.id.uuidString ?? "")", in: w) == nil,
                 "a page in a folder has no pill of its own")

      // Dragging a's pill past b's puts it after b; dragging b's onto the folder's files it.
      @MainActor func pillFrame(_ id: UUID) -> NSRect? { E2EViewFrames.frame("strip.pill.\(id.uuidString)", in: w) }
      @MainActor func order() -> [UUID] { workspace.primaryTabs.filter { $0.parent == nil }.map(\.id) }
      let aPill = try ctx.unwrap(pillFrame(a.id), "a's pill"), bPill0 = try ctx.unwrap(pillFrame(b.id), "b's pill")
      let drag = await E2EDragGesture.begin(at: NSPoint(x: aPill.minX + 20, y: aPill.midY), in: w)
      // Lifted, with nothing pinned the Pinned section's place opens at the row's start and the pills move along: b's
      // place is read again then.
      await drag.move(to: NSPoint(x: aPill.minX + 34, y: aPill.midY), duration: 0.1)
      try await ctx.waitUntil("a's pill lifted", timeout: 3) { E2EViewFrames.frame("strip.draggedPill", in: w) != nil }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("b's pill after lift", timeout: 3) { pillFrame(b.id) }
      let bLifted = pillFrame(b.id) ?? bPill0
      // Carried shrunk to its icon (`StripDrag.carriedWidth`), under the pointer: where it lands shows, not what it is.
      let carried = try ctx.unwrap(E2EViewFrames.frame("strip.draggedPill", in: w), "the carried pill")
      ctx.expect(carried.width <= StripDrag.carriedWidth + 0.5 && carried.minX <= aPill.minX + 34 && carried.maxX >= aPill.minX + 34,
                 "a's pill carried as its icon, under the pointer", NSStringFromRect(carried))
      await drag.move(to: NSPoint(x: bLifted.maxX - 10, y: aPill.midY), duration: 0.35)
      await drag.release()
      try await ctx.waitUntil("a moved right after b", timeout: 3) {
        let o = order(); guard let i = o.firstIndex(of: b.id) else { return false }
        return o.indices.contains(i + 1) && o[i + 1] == a.id
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("pills after reorder", timeout: 3) { [pillFrame(b.id), pillFrame(folder.id)] }
      let bPill = try ctx.unwrap(pillFrame(b.id), "b's pill after the move")
      let folderPill = try ctx.unwrap(pillFrame(folder.id), "the folder's pill")
      let file = await E2EDragGesture.begin(at: NSPoint(x: bPill.minX + 20, y: bPill.midY), in: w)
      await file.move(to: NSPoint(x: bPill.minX + 34, y: bPill.midY), duration: 0.1)
      try await ctx.waitUntil("b's pill lifted", timeout: 3) { E2EViewFrames.frame("strip.draggedPill", in: w) != nil }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("folder pill after lift", timeout: 3) { pillFrame(folder.id) }
      let folderLifted = pillFrame(folder.id) ?? folderPill
      await file.move(to: NSPoint(x: folderLifted.midX, y: folderLifted.midY), duration: 0.35)
      let currentFolder = try ctx.unwrap(pillFrame(folder.id), "the folder's live frame")
      await file.move(to: NSPoint(x: currentFolder.midX, y: currentFolder.midY), duration: 0.12)
      try await ctx.waitUntil("the folder hold settles", timeout: 3) { StripPillDragProbe.holdReady }
      await file.release()
      try await ctx.waitUntil("b is in the folder", timeout: 3) { b.folderID == folder.id }
      ctx.log("folder drop: folder pill \(NSStringFromRect(folderPill)), b's \(NSStringFromRect(bPill)); \(StripPillDragProbe.ends.suffix(1).joined())")
      try await ctx.waitUntil("b has no pill of its own now", timeout: 3) { pillFrame(b.id) == nil }
      // Out again, for the click below.
      app.actions.takeOutOfFolder([b])
      try await ctx.waitUntil("b's pill is back", timeout: 3) { pillFrame(b.id) != nil }

      // An open drop-down holds a hover-revealed strip out, as a popover holds the floating sidebar.
      app.sidebar.stripDropDown = folder.id
      try await ctx.waitUntil("the drop-down holds the strip", timeout: 2) { layout.showingLeftPanelPopover }
      app.sidebar.stripDropDown = nil
      try await ctx.waitUntil("and lets go", timeout: 2) { !layout.showingLeftPanelPopover }

      // A click on b's pill goes to b.
      let pill = try ctx.unwrap(E2EViewFrames.frame("strip.pill.\(b.id.uuidString)", in: w), "b's pill")
      await E2EInput.click(at: NSPoint(x: pill.midX, y: pill.midY), in: w)
      try await ctx.waitUntil("b's pill opens b", timeout: 5) { workspace.primaryTab === b }
      ctx.expect(workspace.primaryTab !== a, "the page shown changed")

      // Pages into Side from the strip, as a row's drag to the right side does.
      // a's pill pulled down into the page, past the strip's 40 pt (`StripDrag.intoPageDistance`): the split screen's drop
      // target over the page's right half, as from a row; let
      // go there, a is the Side page.
      let aPill1 = try ctx.unwrap(pillFrame(a.id), "a's pill")
      let split = await E2EDragGesture.begin(at: NSPoint(x: aPill1.minX + 20, y: aPill1.midY), in: w)
      await split.move(to: NSPoint(x: aPill1.minX + 24, y: aPill1.midY - 90), duration: 0.25)
      ctx.log("pill drag: \(StripPillDragProbe.changes) changes, last \(StripPillDragProbe.translation), hand-offs \(StripPillDragProbe.handOffs), drag on after it \(StripPillDragProbe.afterHandOff), now \(app.sidebar.tabDrag != nil), pill \(NSStringFromRect(aPill1))")
      try await ctx.waitUntil("the pill's drag is the sidebar's page drag", timeout: 3) { d.e2eDragProjection() != nil }
      try await ctx.waitUntil("the split screen's drop target over the page", timeout: 3) { d.e2eSplitDropTargetFrame() != nil }
      // Over the page the strip's drop areas stay, as the column's do (2026-12-06): Pin, Side's flag and drop area.
      try await ctx.waitUntil("the strip's drop areas stay over the page", timeout: 3) {
        E2EViewFrames.frame("strip.pin.cell", in: w) != nil && E2EViewFrames.frame("strip.side.cell", in: w) != nil
          && E2EViewFrames.frame("strip.sideLabel", in: w) != nil
      }
      ctx.capture(w, "drop-areas-over-page")
      let target = try ctx.unwrap(d.e2eSplitDropTargetFrame(), "drop target")
      ctx.expect(target.minX >= width / 2 - 40, "on the page's right half", NSStringFromRect(target))
      await split.move(to: NSPoint(x: target.midX, y: target.midY), duration: 0.3)
      try await self.sidebarAtRest(ctx, in: w)
      if let image = E2ECapture.windowImage(w) { ctx.attach(E2ECapture.pngData(image) ?? Data(), name: "strip-pill-drop-target.png") }
      await split.release()
      try await ctx.waitUntil("a opens in Side", timeout: 3) { a.displayInSideView && workspace.secondaryTab === a }
      try await ctx.waitUntil("the drag is over", timeout: 3) { d.e2eDragProjection() == nil && !app.sidebar.isDragging }
      ctx.expect(workspace.primaryTab === b, "Main keeps b")

      // a's (Side) pill, the only Side page, lifted: Side holds nothing else, so its drop area shows after the label, as
      // the column's empty Side section does in a drag. Let go on it, a stays in Side (his 6 Dec note: "if you drop it
      // there it becomes a main page").
      try await ctx.waitUntil("a's pill after the Side label", timeout: 3) {
        guard let pill = pillFrame(a.id), let label = E2EViewFrames.frame("strip.sideLabel", in: w) else { return false }
        return pill.minX >= label.maxX - 0.5
      }
      let aSide = try ctx.unwrap(pillFrame(a.id), "a's Side pill")
      // Main's flag at the row's start, before b, and Side's before a: what tells the two apart in one row.
      let mainFlag = try ctx.unwrap(E2EViewFrames.frame("strip.mainLabel", in: w), "Main's flag next to a Side page")
      let bMain = try ctx.unwrap(pillFrame(b.id), "b's pill")
      ctx.expect(mainFlag.maxX <= bMain.minX, "Main's flag before Main's pages", "\(NSStringFromRect(mainFlag)) \(NSStringFromRect(bMain))")
      ctx.capture(w, "section-flags")
      let keep = await E2EDragGesture.begin(at: NSPoint(x: aSide.minX + 20, y: aSide.midY), in: w)
      await keep.move(to: NSPoint(x: aSide.minX + 34, y: aSide.midY), duration: 0.1)
      try await ctx.waitUntil("Side's drop area while its only page is dragged", timeout: 3) {
        E2EViewFrames.frame("strip.side.cell", in: w) != nil
      }
      let sideCell = try ctx.unwrap(E2EViewFrames.frame("strip.side.cell", in: w), "Side's drop area")
      let sideLabel = try ctx.unwrap(E2EViewFrames.frame("strip.sideLabel", in: w), "the Side label")
      ctx.expect(sideCell.minX >= sideLabel.maxX - 0.5, "the drop area after the label", "\(NSStringFromRect(sideLabel)) \(NSStringFromRect(sideCell))")
      await keep.move(to: NSPoint(x: sideCell.midX, y: sideCell.midY), duration: 0.35)
      try await self.sidebarAtRest(ctx, in: w)
      ctx.capture(w, "side-cell-lit")
      await keep.release()
      try await ctx.waitUntil("side cell drop ended", timeout: 3) { !(app.dragController.strip?.row.drag.showsDropAreas ?? false) }
      ctx.log("side cell drop: \(StripPillDragProbe.ends.suffix(1).joined())")
      ctx.expect(a.displayInSideView, "a let go on Side's drop area stays in Side")
      // The label is no drop area of its own (the column's Side header isn't): with Side empty it stands for Main's end,
      // so a let go on it comes back to Main.
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("a's Side pill", timeout: 3) { pillFrame(a.id) }
      let aSide2 = try ctx.unwrap(pillFrame(a.id), "a's Side pill")
      let label = try ctx.unwrap(E2EViewFrames.frame("strip.sideLabel", in: w), "the Side label")
      let back = await E2EDragGesture.begin(at: NSPoint(x: aSide2.minX + 20, y: aSide2.midY), in: w)
      // Lifted, Side's drop area opens after the label and the pills make room for it: the label is aimed at where it is then.
      await back.move(to: NSPoint(x: aSide2.minX + 34, y: aSide2.midY), duration: 0.1)
      try await ctx.waitUntil("Side's drop area open for label drag", timeout: 3) { E2EViewFrames.frame("strip.side.cell", in: w) != nil }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("Side label after lift", timeout: 3) { E2EViewFrames.frame("strip.sideLabel", in: w) }
      let liftedLabel = E2EViewFrames.frame("strip.sideLabel", in: w) ?? label
      await back.move(to: NSPoint(x: liftedLabel.midX, y: aSide2.midY), duration: 0.35)
      await back.release()
      try await ctx.waitUntil("a back in Main", timeout: 3) { !a.displayInSideView }
      ctx.log("label drop: a's pill \(NSStringFromRect(aSide2)), label \(NSStringFromRect(label)); \(StripPillDragProbe.ends.suffix(2).joined(separator: "; "))")
      // With Side empty, the label and Side's drop area show at the strip's end while a pill is dragged: b let go on the
      // area goes to Side.
      try await ctx.waitUntil("no label with Side empty", timeout: 3) { E2EViewFrames.frame("strip.sideLabel", in: w) == nil }
      let bPill2 = try ctx.unwrap(pillFrame(b.id), "b's pill")
      let across = await E2EDragGesture.begin(at: NSPoint(x: bPill2.minX + 20, y: bPill2.midY), in: w)
      await across.move(to: NSPoint(x: bPill2.minX + 34, y: bPill2.midY), duration: 0.1)
      try await ctx.waitUntil("the label and Side's drop area while b's pill is dragged", timeout: 3) {
        E2EViewFrames.frame("strip.sideLabel", in: w) != nil && E2EViewFrames.frame("strip.side.cell", in: w) != nil
      }
      // Pulled into the page first: the page drag carries it, and the drop areas stay; back on the strip, Side's takes it.
      await across.move(to: NSPoint(x: bPill2.minX + 40, y: bPill2.midY - 90), duration: 0.25)
      try await ctx.waitUntil("b's pill is the page drag's", timeout: 3) { app.sidebar.isDragging }
      try await self.sidebarAtRest(ctx, in: w)
      ctx.expect(E2EViewFrames.frame("strip.side.cell", in: w) != nil, "Side's drop area stays while b is over the page")
      let endCell = try ctx.unwrap(E2EViewFrames.frame("strip.side.cell", in: w), "Side's drop area at the end")
      await across.move(to: NSPoint(x: endCell.midX, y: bPill2.midY - 20), duration: 0.3)
      await across.move(to: NSPoint(x: endCell.midX, y: bPill2.midY), duration: 0.2)
      try await ctx.waitUntil("Side's drop area lit", timeout: 3) { app.dragController.strip?.row.drag.overSideCell == true }
      await across.release()
      ctx.log("end cell drop: cell \(NSStringFromRect(endCell)); \(StripPillDragProbe.ends.suffix(1).joined())")
      try await ctx.waitUntil("b in Side", timeout: 3) { b.displayInSideView }
      // Back as it was for what follows: b in Main and shown, no split screen.
      app.actions.sendPagesAcross([b], toSide: false)
      app.actions.goToTab(b)
      try await ctx.waitUntil("b back in Main, shown", timeout: 3) { !b.displayInSideView && workspace.primaryTab === b }
      if app.rightPanel.showing { app.rightPanel.showing = false }

      // Hidden: above the window; the card takes the top again.
      app.setLeftPanel(showing: false, floating: true)
      try await ctx.waitUntil("hidden above the window", timeout: 3) { strip().map { $0.minY >= height } ?? false }
      ctx.expect(E2EViewFrames.frame("sidebar", in: w) == nil || (strip().map { $0.minY >= height } ?? true),
                 "a hidden strip isn't on screen")
      let bBrowser = try ctx.unwrap(d.e2eBrowser(tabID: b.id.uuidString), "b's browser")
      @MainActor func bCard() -> NSRect? { bBrowser.view.superview.map { $0.convert($0.bounds, to: nil) } }
      /// The page's own view (the card's clip around it moves with the band; the page doesn't).
      @MainActor func bPage() -> NSRect { bBrowser.view.convert(bBrowser.view.bounds, to: nil) }
      try await ctx.waitUntil("the card takes the top again", timeout: 3) {
        bCard().map { $0.maxY > height - ShellGeometry.stripHeight } ?? false
      }
      try await ctx.waitUntilSteady("page frame after hide", timeout: 3) { bPage() }
      let hidden = bPage()

      // The top edge (as the edge would in a background run) brings it back as a panel over the page.
      if w.isKeyWindow {
        for _ in 0..<3 where !layout.showLeftPanel {
          await E2EInput.hover(to: NSPoint(x: width / 2, y: height - 0.5), in: w)
          await ctx.sleep(0.12)
        }
        try await ctx.waitUntil("the top edge reveals the strip", timeout: 2) { layout.showLeftPanel }
      } else {
        ctx.log("revealed as the edge hover does (background run: the window isn't key)")
        withAppAnimation(.fastSnap) { layout.showLeftPanel = true; layout.showTopBar = true }
      }
      try await ctx.waitUntil("the panel is in", timeout: 3) {
        strip().map { near($0.maxY, height - ShellGeometry.floatingSidebarInset) } ?? false
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("revealed strip", timeout: 3) { strip() }
      ctx.expect(bPage() == hidden, "the panel comes over the page; the page doesn't move",
                 "\(NSStringFromRect(hidden)) → \(NSStringFromRect(bPage())), its card \(bCard().map(NSStringFromRect) ?? "none")")
      // One reveal at the top: the top bar comes down under the panel, stacked, never under it.
      // (The title row's own title: its right-hand buttons are the revealed strip's.)
      let bar = try ctx.unwrap(E2EViewFrames.frame("topbar.titleArea", in: w), "the top bar's title")
      ctx.expect(strip().map { bar.maxY <= $0.minY + 1 } ?? false, "the top bar right under the revealed strip",
                 "bar \(NSStringFromRect(bar)), strip \(strip().map(NSStringFromRect) ?? "none")")

      // A drop-down open on the revealed strip, then another workspace: its pill goes, and the hold with it (the strip
      // mustn't stay out, held by a drop-down that is gone).
      app.sidebar.stripDropDown = folder.id
      try await ctx.waitUntil("the drop-down holds the strip", timeout: 2) { layout.showingLeftPanelPopover }
      let other = try ctx.unwrap(app.library.workspaces.first { $0 !== workspace && !$0.isSpecial }, "another workspace")
      app.pickWorkspace(other)
      try await ctx.waitUntil("the hold goes with the pill", timeout: 3) {
        !layout.showingLeftPanelPopover && app.sidebar.stripDropDown == nil
      }
      app.pickWorkspace(workspace)
      try await ctx.waitUntil("back", timeout: 3) { app.currentWorkspace === workspace }

      // The same top-edge hover brings the bar with the strip, and they go together, "Always show top bar" off as on (in
      // the foreground lane, where the window is key: `--foreground`).
      try await ctx.env.ensureForeground(w)
      if w.isKeyWindow {
        let autoHide = layout.autoHideTopBar
        ctx.onCleanup { layout.autoHideTopBar = autoHide }
        layout.autoHideTopBar = true
        await E2EInput.hover(to: NSPoint(x: width / 2, y: height / 2), in: w)
        try await ctx.waitUntil("away from the top, both go", timeout: 3) { !layout.showLeftPanel && !layout.currentShowTopBar }
        for _ in 0..<3 where !layout.showLeftPanel {
          await E2EInput.hover(to: NSPoint(x: width / 2, y: height - 0.5), in: w)
          await ctx.sleep(0.12)
        }
        try await ctx.waitUntil("one top-edge hover brings both", timeout: 2) { layout.showLeftPanel && layout.currentShowTopBar }
        // Down onto the bar under the panel: both stay.
        await E2EInput.hover(to: NSPoint(x: width / 2, y: height - ShellGeometry.stripHeight - 20), in: w)
        await ctx.sleep(0.4)
        ctx.expect(layout.showLeftPanel && layout.currentShowTopBar, "on the bar under it, both stay out")
        await E2EInput.hover(to: NSPoint(x: width / 2, y: height / 2), in: w)
        try await ctx.waitUntil("and go together", timeout: 3) { !layout.showLeftPanel && !layout.currentShowTopBar }

        // The strip held out some other way (focus mode, then the toggle): the top edge still brings the bar, under it.
        app.setFocusMode(true)
        ctx.onCleanup { app.setFocusMode(false) }
        try await ctx.waitUntil("focus mode", timeout: 3) { app.focus.focusMode }
        withAppAnimation(.fastSnap) { layout.toggleLeftPanel(focusMode: true) }
        try await ctx.waitUntil("the toggle brings the strip out, floating", timeout: 3) { layout.showLeftPanel && layout.leftPanelFloatingEnabled }
        await E2EInput.hover(to: NSPoint(x: width / 2, y: height / 2), in: w)
        try await ctx.waitUntil("the bar hidden", timeout: 3) { !layout.currentShowTopBar }
        ctx.expect(layout.showLeftPanel, "the strip stays out (not the hover's)")
        for _ in 0..<3 where !layout.currentShowTopBar {
          await E2EInput.hover(to: NSPoint(x: width / 2, y: height - 0.5), in: w)
          await ctx.sleep(0.12)
        }
        try await ctx.waitUntil("the top edge brings the bar under it", timeout: 2) { layout.currentShowTopBar }
        if let bar = E2EViewFrames.frame("topbar.titleArea", in: w), let panel = strip() {
          ctx.expect(bar.maxY <= panel.minY + 1, "under the strip", "bar \(NSStringFromRect(bar)), strip \(NSStringFromRect(panel))")
        }
        await E2EInput.hover(to: NSPoint(x: width / 2, y: height / 2), in: w)
        try await ctx.waitUntil("and goes past it, the strip staying", timeout: 3) { !layout.currentShowTopBar && layout.showLeftPanel }
        app.setFocusMode(false)
        try await ctx.waitUntil("out of focus mode", timeout: 3) { !app.focus.focusMode }
        layout.autoHideTopBar = autoHide
        withAppAnimation(nil) { layout.showLeftPanel = true }
      } else {
        ctx.log("the bar-with-strip hover isn't checked: a background run's window isn't key")
      }

      // ⌘ held with the workspace row on and the strip hidden: there's no row at the top to open, so nothing brings it
      // out (it stayed out).
      withAppAnimation(nil) { layout.showLeftPanel = false }
      try await ctx.waitUntil("strip hidden before command hold", timeout: 3) { !layout.showLeftPanel }
      try await self.sidebarAtRest(ctx, in: w)
      ctx.expect(!app.edgeReveal.acquire(.commandHold), "no lease for a row the strip doesn't have")
      await ctx.sleep(0.4)
      ctx.expect(!layout.showLeftPanel, "the strip stays hidden")
      app.edgeReveal.release(.commandHold)
    }

    // The sidebar's own buttons (Ask Dew by default) are the strip's, at its end; no Lazy Search there (its + opens a new
    // page in it), and no button to hide it (its shortcut and command do); the title row under it keeps only the page's and is slim (the card 4 pt
    // under the strip, its band 36). The bar and the strip still hide together: "Always show top bar" off, the title row
    // shows while docked, hiding the strip hides both, the top edge brings both, and on the left the setting rules again.
    s.test("sidebar at the top: Ask Dew is the strip's, focus mode and the side page's too, docked or revealed, no Lazy Search or hide-strip button, the title row slim, both hide together",
           timeout: 60, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let layout = app.layout
      let (floating, shown) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel)
      let placement = app.sidebarPlacement
      let autoHide = app.preferences.enableAutoHideTopBar
      ctx.onCleanup {
        app.preferences.enableAutoHideTopBar = autoHide
        layout.autoHideTopBar = autoHide
        app.setLeftPanel(showing: shown, floating: floating)
        app.sidebarPlacement = placement
      }
      let ids = try await ctx.workspace(d, "Top strip title row", tree: [("a", []), ("b", [])],
                                        urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html")])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      await d.e2eSelectWorkspace(id: ids.ws)
      app.actions.goToTab(try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == ids["a"] }, "page a"))
      let browser = try await ctx.readyBrowser(d, w, ids["a"])
      let height = try ctx.unwrap(w.contentView, "content view").bounds.height
      let width = try ctx.unwrap(w.contentView, "content view").bounds.width
      @MainActor func strip() -> NSRect? { E2EViewFrames.frame("sidebar", in: w, pastLeftEdge: true) }
      @MainActor func card() -> NSRect? { browser.view.superview.map { $0.convert($0.bounds, to: nil) } }
      func near(_ x: CGFloat, _ y: CGFloat) -> Bool { abs(x - y) <= 1 }
      let dewAgentInRow = app.preferences.buttonLayout.place(of: .dewAgent) == .sidebar
      ctx.log("Ask Dew's place: \(app.preferences.buttonLayout.place(of: .dewAgent)?.rawValue ?? "hidden"), workspace row \(app.workspaceRow.isOn)")
      let buttons = dewAgentInRow ? ["topbar.dewAgent"] : []
      // The title row's right-hand buttons ("Your buttons", the top bar's place): in the strip, docked or revealed from the
      // edge, so the slim row under it has the page's title alone and focus mode's button is there to leave it by.
      let barButtons = [ButtonLayout.BuiltIn.focusMode, .splitScreen]
        .filter { app.preferences.buttonLayout.place(of: $0) == .topBar }.map { "topbar.\($0.anchorName)" }

      /// Each button's frame, after checking it's drawn once, in the strip; and no hide-strip button anywhere.
      @MainActor func row(_ what: String, barButtonsInStrip: Bool) throws -> [String: NSRect] {
        var out: [String: NSRect] = [:]
        let panel = try ctx.unwrap(strip(), "the strip (\(what))")
        for id in barButtons {
          let all = E2EViewFrames.frames(id, in: w)
          ctx.expect(all.count == 1, "\(id) is drawn once (\(what))", all.map(NSStringFromRect).joined(separator: ", "))
          guard let f = E2EViewFrames.frame(id, in: w) else { continue }
          let inStrip = f.minY >= panel.minY - 1 && f.maxY <= panel.maxY + 1
          ctx.expect(inStrip == barButtonsInStrip, "\(id) \(barButtonsInStrip ? "in the strip" : "in the title row") (\(what))",
                     "\(NSStringFromRect(f)), strip \(NSStringFromRect(panel))")
        }
        for id in buttons {
          let all = E2EViewFrames.frames(id, in: w)
          ctx.expect(all.count == 1, "\(id) is drawn once (\(what))", all.map(NSStringFromRect).joined(separator: ", "))
          let f = try ctx.unwrap(E2EViewFrames.frame(id, in: w), "\(id) (\(what))")
          out[id] = f
          ctx.expect(f.minY >= panel.minY - 1 && f.maxY <= panel.maxY + 1 && f.maxX <= panel.maxX,
                     "\(id) in the strip (\(what))", "\(NSStringFromRect(f)), strip \(NSStringFromRect(panel))")
        }
        if let list = E2EViewFrames.frame("strip.allPages", in: w) { out["strip.allPages"] = list }
        ctx.expect(E2EViewFrames.frames("topbar.sidebarToggle", in: w).isEmpty, "no hide-strip button (\(what))")
        if dewAgentInRow, let key = E2EViewFrames.tagged("topbar.dewAgent", in: w)?.view as? TopBarButton {
          ctx.expect(key.keyTitle == "Ask Dew", "Ask Dew is its key, as with the sidebar on the left (\(what))")
        }
        return out
      }
      // Ask Dew and ☰ stay where they are, docked or revealed (the strip keeps focus mode's and the side page's button).
      @MainActor func same(_ a: [String: NSRect], _ b: [String: NSRect], _ what: String) {
        for id in buttons + ["strip.allPages"] {
          guard let x = a[id], let y = b[id] else { continue }
          ctx.expect(near(x.minX, y.minX) && near(x.width, y.width), "\(id) doesn't move sideways (\(what))",
                     "\(NSStringFromRect(x)) → \(NSStringFromRect(y))")
        }
      }

      // "Always show top bar" off, stored: it doesn't apply in Top.
      app.preferences.enableAutoHideTopBar = true
      layout.autoHideTopBar = true
      app.setLeftPanel(showing: true, floating: false)
      app.sidebarPlacement = .top
      try await ctx.waitUntil("the strip is docked at the top", timeout: 3) { strip().map { near($0.maxY, height) } ?? false }
      try await ctx.waitUntil("docked, the title row shows (Always show top bar off)", timeout: 3) {
        layout.currentShowTopBar && !layout.topBarFloating
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("docked card", timeout: 3) { [strip(), card()] }
      let docked = try row("docked", barButtonsInStrip: true)
      // Slim: the page's card starts the column margin (`ShellGeometry.stripCardGap`) under the strip (inside its 1 pt outline).
      if let panel = strip(), let page = card() {
        ctx.expect(abs(page.maxY - (panel.minY - ShellGeometry.stripCardGap - 1)) <= 1, "the card starts one margin under the strip",
                   "card \(NSStringFromRect(page)), strip \(NSStringFromRect(panel))")
      }
      if let image = E2ECapture.windowImage(w) { ctx.attach(E2ECapture.pngData(image) ?? Data(), name: "title-row-docked.png") }

      // Hidden by its shortcut (⌘←, the toggle's action): the strip and the title row go together, and the page runs to the top.
      withAppAnimation(nil) { layout.toggleLeftPanel(focusMode: false) }
      try await ctx.waitUntil("both hidden", timeout: 3) {
        !layout.showLeftPanel && !layout.currentShowTopBar && (strip().map { $0.minY >= height } ?? true)
      }
      try await ctx.waitUntil("the page's card takes the title row's place", timeout: 3) {
        card().map { $0.maxY > height - ShellGeometry.topBarHeight } ?? false
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("hidden card", timeout: 3) { card() }
      if let image = E2ECapture.windowImage(w) { ctx.attach(E2ECapture.pngData(image) ?? Data(), name: "title-row-hidden.png") }

      // The top edge brings both, stacked (as the edge does in a background run, where the window isn't key).
      if w.isKeyWindow {
        for _ in 0..<3 where !layout.showLeftPanel {
          await E2EInput.hover(to: NSPoint(x: width / 2, y: height - 0.5), in: w)
          await ctx.sleep(0.12)
        }
      } else {
        ctx.log("revealed as the edge hover does (background run: the window isn't key)")
        withAppAnimation(.fastSnap) { layout.showLeftPanel = true; layout.showTopBar = true }
      }
      try await ctx.waitUntil("the edge brings both", timeout: 3) {
        layout.showLeftPanel && layout.currentShowTopBar
          && (strip().map { near($0.maxY, height - ShellGeometry.floatingSidebarInset) } ?? false)
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("revealed strip", timeout: 3) { strip() }
      same(docked, try row("revealed", barButtonsInStrip: true), "docked → revealed")

      // Docked again from the reveal by its shortcut.
      withAppAnimation(nil) { layout.toggleLeftPanel(focusMode: false) }
      try await ctx.waitUntil("docked again", timeout: 3) {
        !layout.leftPanelFloatingEnabled && layout.currentShowTopBar && (strip().map { near($0.maxY, height) } ?? false)
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("re-docked strip", timeout: 3) { strip() }
      same(docked, try row("docked again", barButtonsInStrip: true), "revealed → docked")

      // Back on the left the stored setting rules again: the bar hides until the top edge.
      app.sidebarPlacement = .left
      try await ctx.waitUntil("on the left, Always show top bar off hides the bar", timeout: 3) {
        layout.topBarFloating && !layout.currentShowTopBar
      }
      ctx.expect(app.preferences.enableAutoHideTopBar, "the stored setting is as it was")
    }

    // The strip holds two rows of buttons side by side: the sidebar's, then the title row's, each folding into its own
    // "…". With every one of the title row's folded, its "…" would sit right after the sidebar's: one shows then, listing
    // both rows' folded buttons, the sidebar's first. While customizing each row keeps its own.
    s.test("sidebar at the top and bottom: a narrow strip shows one \"…\" for both rows, its list holds both rows' folded buttons and runs each; customizing gives each row its own",
           timeout: 150, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let layout = app.layout
      let (floating, shown) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel)
      let placement = app.sidebarPlacement
      let savedButtons = app.preferences.buttonLayout, savedScheme = app.preferences.colorScheme
      let frame = w.frame
      ctx.onCleanup {
        app.buttonEditing.done()
        app.preferences.buttonLayout = savedButtons
        app.preferences.colorScheme = savedScheme
        app.updatePalette()
        w.setFrame(frame, display: true)
        app.setLeftPanel(showing: shown, floating: floating)
        app.sidebarPlacement = placement
      }
      let ids = try await ctx.workspace(d, "Strip overflow", tree: [("a", []), ("b", [])],
                                        urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html")])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      await d.e2eSelectWorkspace(id: ids.ws)
      let page = try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == ids["a"] }, "page a")
      app.actions.goToTab(page)
      _ = try await ctx.readyBrowser(d, w, ids["a"])
      ctx.onCleanup { if page.pinned { page.pinned = false } }
      // Three favorites in their well, as a person's strip often has: the rows run short of room sooner (at the bottom,
      // with no window buttons in the strip, the title row keeps a button at the least width without them).
      var favorites: [BrowserTab] = []
      ctx.onCleanup { for tab in favorites { app.library.removeFavorite(tab) } }
      for (path, title) in [("/nav/a.html", "Nav A"), ("/nav/b.html", "Nav B"), ("/nav/c.html", "Nav C")] {
        if let tab = app.actions.addFavorite(url: try ctx.fixture(path), title: title, open: false) { favorites.append(tab) }
      }
      ctx.expect(favorites.count == 3, "three favorites", "\(favorites.count)")
      // Dew's own layout (Ask Dew in the sidebar's row; focus mode and the side page's in the title row's) and two of the
      // person's own in each row.
      var buttons = ButtonLayout.standard
      let sidebarOwn: [CommandID] = [.moveMainPage, .copyLinkMainPage], barOwn: [CommandID] = [.pinMainPage, .zoomReset]
      for id in sidebarOwn { buttons.add(id, to: .sidebar) }
      for id in barOwn { buttons.add(id, to: .topBar) }
      app.preferences.buttonLayout = buttons
      let sidebarIDs = ["topbar.dewAgent"] + sidebarOwn.map { "topbar.own.\($0.rawValue)" }
      let barIDs = [ButtonLayout.BuiltIn.focusMode, .splitScreen].map { "topbar.\($0.anchorName)" } + barOwn.map { "topbar.own.\($0.rawValue)" }
      // Its own button: a folded built-in's guide anchor rides on the "…" (a probe in an `AnchorHost`), which isn't it.
      @MainActor func visible(_ id: String) -> Bool {
        E2EViewFrames.tagged(id, in: w).map { found in !sequence(first: found.view, next: \.superview).contains { $0 is AnchorHost } } ?? false
      }
      @MainActor func strip() -> NSRect? { E2EViewFrames.frame("sidebar", in: w, pastLeftEdge: true) }
      let (sideMore, barMore) = ("topbar.overflow.sidebar", "topbar.overflow.topBar")
      /// `w` (and the list, when open) in light and in dark, then the theme as it was.
      @MainActor func captureBoth(_ name: String, list: NSWindow? = nil) async throws {
        for scheme in [ColorSchemeSetting.light, .dark] {
          app.preferences.colorScheme = scheme
          app.updatePalette()
          try await self.waitAppearance(ctx, in: w, dark: scheme == .dark, extra: list.map { [$0] } ?? [])
          ctx.capture(w, "\(name)-\(scheme.rawValue)")
          if let list { ctx.capture(list, "\(name)-list-\(scheme.rawValue)") }
        }
        app.preferences.colorScheme = savedScheme
        app.updatePalette()
      }
      // A 2x run (`DEW_E2E_PIXEL_2X`): on the host's Retina screen, for 2x captures; nothing otherwise.
      try await PixelScreen.moveToTwoX(w, ctx)
      let home = w.frame

      for edge in [SidebarPlacement.top, .bottom] {
        w.setFrame(NSRect(x: home.minX, y: home.minY, width: 1300, height: frame.height), display: true)
        app.setLeftPanel(showing: true, floating: false)
        app.sidebarPlacement = edge
        try await ctx.waitUntil("the strip is docked at the \(edge.rawValue)", timeout: 3) {
          guard let f = strip() else { return false }
          return layout.showLeftPanel && abs(f.width - 1300) <= 1.5
        }
        try await self.sidebarAtRest(ctx, in: w)
        try await ctx.waitUntilSteady("wide strip (\(edge.rawValue))", timeout: 3) { strip() }
        ctx.expect(barIDs.allSatisfy(visible) && sidebarIDs.allSatisfy(visible) && !visible(sideMore) && !visible(barMore),
                   "at 1300 pt every button shows, no \"…\" (\(edge.rawValue))")
        // Narrower step by step: whenever none of the title row's buttons shows, its "…" is the strip's one.
        var both: CGFloat?
        for width in stride(from: CGFloat(1300), through: Metrics.windowMinSize.width, by: -20) {
          w.setFrame(NSRect(x: home.minX, y: home.minY, width: width, height: frame.height), display: true)
          try await ctx.waitUntil("strip resized to \(Int(width))", timeout: 3) {
            strip().map { abs($0.width - width) <= 1.5 } ?? false
          }
          try await self.sidebarAtRest(ctx, in: w)
          let barShows = barIDs.contains(where: visible)
          ctx.log("\(edge.rawValue) \(Int(width)) pt: sidebar \(sidebarIDs.filter(visible).count)/\(sidebarIDs.count)\(visible(sideMore) ? " …" : ""), title row \(barIDs.filter(visible).count)/\(barIDs.count)\(visible(barMore) ? " …" : "")")
          if visible(sideMore), visible(barMore), let a = E2EViewFrames.frame(sideMore, in: w), let b = E2EViewFrames.frame(barMore, in: w) {
            ctx.expect(barShows, "at \(Int(width)) pt (\(edge.rawValue)) the two \"…\" have the title row's buttons between them",
                       "\(NSStringFromRect(a)), \(NSStringFromRect(b))")
          }
          if !barShows, visible(barMore), !sidebarIDs.allSatisfy(visible), both == nil { both = width }
        }
        let narrow = try ctx.unwrap(both, "a width where both rows fold (\(edge.rawValue))")
        w.setFrame(NSRect(x: home.minX, y: home.minY, width: narrow, height: frame.height), display: true)
        try await ctx.waitUntil("strip at narrow width", timeout: 3) {
          strip().map { abs($0.width - narrow) <= 1.5 } ?? false
        }
        try await self.sidebarAtRest(ctx, in: w)
        try await captureBoth("strip-one-overflow-\(edge.rawValue)")
        ctx.expect(!visible(sideMore), "at \(Int(narrow)) pt (\(edge.rawValue)) the sidebar's row has no \"…\" of its own")

        // Its list: the sidebar's folded first (they read first), then the title row's; each row runs its own command.
        let more = try await ctx.visibleControl(barMore, in: w, "the strip's \"…\"")
        await E2EInput.click(at: NSPoint(x: more.midX, y: more.midY), in: w)
        let foldedSidebar = sidebarOwn.filter { !visible("topbar.own.\($0.rawValue)") }
        // The last-placed folds first: Copy link.
        let side = try ctx.unwrap(foldedSidebar.last, "a folded button of the sidebar's row")
        let (list, sideRow) = try await E2EWindowHelpers.frameInAnyWindow(ctx, "buttonOverflow.command:\(side.rawValue)", timeout: 3)
        let barRow = try ctx.unwrap(E2EViewFrames.frame("buttonOverflow.command:\(CommandID.pinMainPage.rawValue)", in: list),
                                    "the title row's Pin page in the list")
        // Window points, from the bottom up: higher is first.
        ctx.expect(sideRow.minY > barRow.minY, "the sidebar's folded buttons come first",
                   "\(NSStringFromRect(sideRow)), \(NSStringFromRect(barRow))")
        await E2EInput.click(at: NSPoint(x: sideRow.midX, y: sideRow.midY), in: list, via: .send)
        try await ctx.waitUntil("the sidebar's \(side.rawValue) ran from the list", timeout: 3) { env.lastExecutedCommandID == side }
        if env.modals.modal != nil { env.modals.dismiss() }
        try await self.sidebarAtRest(ctx, in: w)
        let again = try await ctx.visibleControl(barMore, in: w, "the strip's \"…\"")
        await E2EInput.click(at: NSPoint(x: again.midX, y: again.midY), in: w)
        let (list2, pinRow) = try await E2EWindowHelpers.frameInAnyWindow(ctx, "buttonOverflow.command:\(CommandID.pinMainPage.rawValue)", timeout: 3)
        await E2EInput.click(at: NSPoint(x: pinRow.midX, y: pinRow.midY), in: list2, via: .send)
        try await ctx.waitUntil("the title row's Pin page ran from the list", timeout: 3) {
          env.lastExecutedCommandID == .pinMainPage && page.pinned
        }
        page.pinned = false
        try await self.sidebarAtRest(ctx, in: w)
        // The strip with its list open, light and dark (a list of its own: a theme change makes its rows again).
        let third = try await ctx.visibleControl(barMore, in: w, "the strip's \"…\"")
        await E2EInput.click(at: NSPoint(x: third.midX, y: third.midY), in: w)
        let (list3, _) = try await E2EWindowHelpers.frameInAnyWindow(ctx, "buttonOverflow.command:\(side.rawValue)", timeout: 3)
        try await captureBoth("strip-one-overflow-open-\(edge.rawValue)", list: list3)
        list3.orderOut(nil)
        try await self.sidebarAtRest(ctx, in: w)

        // Customizing: each row its own "…" again (its drop area, its list that row's buttons to edit).
        env.run(.editButtons)
        try await ctx.waitUntil("customizing (\(edge.rawValue))", timeout: 3) { app.buttonEditing.isEditing }
        try await ctx.waitUntil("each row's own \"…\" while customizing (\(edge.rawValue))", timeout: 3) { visible(sideMore) && visible(barMore) }
        try await self.sidebarAtRest(ctx, in: w)
        ctx.capture(w, "strip-one-overflow-customize-\(edge.rawValue)")
        app.buttonEditing.done()
        try await ctx.waitUntil("one \"…\" again once customizing ends (\(edge.rawValue))", timeout: 3) {
          !app.buttonEditing.isEditing && !visible(sideMore) && visible(barMore)
        }
      }
    }

    // The AppKit app drew the floating strip's shadow at the window's width on the first show after a hide by the
    // toggle: a 3 s main-thread stall (a plane the width squared, blurred on the CPU; `CardShadow`).
    s.test("sidebar at the top: the first show after a hide by its shortcut has no long main-thread stretch",
           timeout: 90, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      try await ctx.env.ensureForeground(w)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let (floating, shown) = (app.layout.leftPanelFloatingEnabled, app.layout.showLeftPanel)
      let placement = app.sidebarPlacement
      ctx.onCleanup {
        app.setLeftPanel(showing: shown, floating: floating)
        app.sidebarPlacement = placement
      }
      let ids = try await ctx.workspace(d, "Top strip first show", tree: [("a", ["a1"]), ("b", []), ("c", [])],
                                        urls: [try ctx.fixture("/nav/a.html")])
      await d.e2eSelectWorkspace(id: ids.ws)
      app.setLeftPanel(showing: true, floating: false)
      app.sidebarPlacement = .top
      try await ctx.waitUntil("strip docked at top", timeout: 3) {
        E2EViewFrames.frame("sidebar", in: w).map { abs($0.height - ShellGeometry.stripHeight) <= 1.5 } ?? false
      }
      try await self.sidebarAtRest(ctx, in: w)
      // Its shortcut's action (the strip has no toggle button): hidden, then shown, on the app's curve.
      @MainActor func click() async throws {
        withAppAnimation(.fastSnap) { app.layout.toggleLeftPanel(focusMode: app.focus.focusMode) }
      }
      try await click()
      try await ctx.waitUntil("hidden", timeout: 3) { !app.layout.showLeftPanel }
      try await self.sidebarAtRest(ctx, in: w)
      var woke: CFTimeInterval?
      var longest: CFTimeInterval = 0
      let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity([.afterWaiting, .beforeWaiting]).rawValue, true, 0) { _, activity in
        let now = CACurrentMediaTime()
        if activity == .afterWaiting { woke = now } else if let start = woke { longest = max(longest, now - start) }
      }
      CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
      // Hidden, the title row went with the strip (the toggle with it): shown again by its shortcut, the toggle's action.
      withAppAnimation(.fastSnap) { app.layout.toggleLeftPanel(focusMode: false) }
      try await ctx.waitUntil("shown", timeout: 6) { app.layout.showLeftPanel }
      try await self.sidebarAtRest(ctx, in: w, timeout: 4)
      CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
      ctx.log("first show after a hide: longest main-thread stretch \(Int(longest * 1000)) ms")
      ctx.expect(longest < 0.4, "the first show after a hide takes no long main-thread stretch", "\(Int(longest * 1000)) ms")
    }

    // Hidden, the strip slides up past the window's top. Its frame went there at once while its layer slid, so AppKit
    // drew none of its words on the way (out of the window, their visible rect was empty): only the pills, icons and band
    // slid out, the workspace's name, the page's title and Ask Dew's blank. Here, by its shortcut slowed 8× and into
    // Focus at the app's speed (Focus's slower curve): every word it showed at rest stays drawn while any of it is still
    // in the window, the middle of the slide included; it takes no click on the way, and a move over the chip midway
    // leaves no hover to grow it at the next show; its frame is above the window once it's out; and hidden again, then
    // shown mid-slide, it turns from where it's drawn with no jump and rests docked with its words.
    s.test("sidebar at the top: hidden by its shortcut, the strip keeps its words drawn as it slides out, and comes back whole mid-slide",
           timeout: 90, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let (floating, shown) = (app.layout.leftPanelFloatingEnabled, app.layout.showLeftPanel)
      let placement = app.sidebarPlacement
      let speedWas = Motion.developerFactor
      ctx.onCleanup {
        Motion.developerFactor = speedWas
        app.setLeftPanel(showing: shown, floating: floating)
        app.sidebarPlacement = placement
      }
      let ids = try await ctx.workspace(d, "Strip words", tree: [("a", []), ("b", [])],
                                        urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html")])
      await d.e2eSelectWorkspace(id: ids.ws)
      _ = try await ctx.readyBrowser(d, w, ids["a"])
      app.setLeftPanel(showing: true, floating: false)
      app.sidebarPlacement = .top
      let content = try ctx.unwrap(w.contentView, "content view")
      let height = content.bounds.height
      try await ctx.waitUntil("the strip is docked at the top", timeout: 3) {
        E2EViewFrames.frame("sidebar", in: w).map { abs($0.maxY - height) <= 1.5 } ?? false
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("docked strip", timeout: 3) { E2EViewFrames.frame("sidebar", in: w) }

      @MainActor func find<T: NSView>(_ view: NSView, _ type: T.Type) -> T? {
        (view as? T) ?? view.subviews.lazy.compactMap { find($0, type) }.first
      }
      let strip = try ctx.unwrap(find(content.superview ?? content, SidebarStrip.self), "the strip")
      let panel = try ctx.unwrap(find(strip, SidebarStrip.Panel.self), "the strip's panel")
      @MainActor func texts(_ view: NSView) -> [NSTextField] {
        view.subviews.flatMap { (($0 as? NSTextField).map { [$0] } ?? []) + texts($0) }
      }
      @MainActor func drawn(_ label: NSTextField) -> Bool {
        !label.isHiddenOrHasHiddenAncestor && label.visibleRect.intersects(label.bounds)
      }
      /// How much of the panel shows in the window as drawn (its layer's presentation), 0 to 1.
      @MainActor func showing() -> CGFloat {
        guard let layer = panel.layer else { return 0 }
        var top = layer
        while let up = top.superlayer { top = up }
        let shown = layer.presentation() ?? layer
        let rect = shown.convert(shown.bounds, to: top.presentation() ?? top)
        let inside = rect.intersection(top.bounds)
        return inside.isNull || rect.height <= 0 ? 0 : inside.height / rect.height
      }
      // The words it shows at rest: Ask Dew's, the pages' titles and the workspace's name (with no rail beside it).
      let words = texts(panel).filter { drawn($0) && !$0.stringValue.isEmpty }
      let said = words.map(\.stringValue)
      ctx.log("the strip's words at rest: \(said)")
      ctx.expect(said.contains(DewAgentButton.ask), "Ask Dew shows its words in the strip", "\(said)")
      ctx.expect(words.count >= 2, "the strip shows words beside Ask Dew's", "\(said)")

      /// Hidden by `hide`, the strip slides out: every word it showed at rest stays drawn while any of it shows, the
      /// middle of the slide included, and it takes no click on the way; once out, its frame is above the window.
      @MainActor func slidesOut(_ name: String, midway: (@MainActor () -> Void)? = nil, _ hide: () -> Void) async throws {
        hide()
        var reads = 0, middle = 0, lost: [String] = [], clicked = false
        var midwayDone = midway == nil
        let start = ProcessInfo.processInfo.systemUptime
        while ProcessInfo.processInfo.systemUptime - start < 8 {
          let part = showing()
          if part <= 0 { break }
          if !strip.isShownOnScreen, part < 0.99 {
            reads += 1
            if part > 0.3 && part < 0.7 {
              middle += 1
              if !midwayDone { midwayDone = true; midway?() }
            }
            for label in words where !drawn(label) { lost.append("\(label.stringValue) at \(Int(part * 100)) %") }
            // No click on the way: what the pointer meets where Ask Dew rested is the page's, not the strip's.
            if let ask = words.first(where: { $0.stringValue == DewAgentButton.ask }), let frame = content.superview {
              let point = ask.convert(NSPoint(x: ask.bounds.midX, y: ask.bounds.midY), to: nil)
              if let hit = frame.hitTest(frame.convert(point, from: nil)), hit.isDescendant(of: strip) { clicked = true }
            }
          }
          await ctx.sleep(0.005)
        }
        ctx.expect(reads > 0 && middle > 0, "\(name): the slide out was read, its middle too", "\(reads) reads, \(middle) in the middle")
        ctx.expect(lost.isEmpty, "\(name): every word stays drawn as the strip slides out", lost.prefix(6).joined(separator: ", "))
        ctx.expect(!clicked, "\(name): the strip takes no click as it slides out")
        try await ctx.waitUntil("\(name): its frame is above the window once it's out", timeout: 3) {
          E2EViewFrames.frame("sidebar", in: w, pastLeftEdge: true).map { $0.minY >= height - 0.5 } ?? true
        }
      }

      // Midway, a move over where the workspace chip rested, as the row's tracking area delivers one under a pointer
      // nudged on the chip as it goes: the chip's hover isn't held past the slide (no exit comes once it's out), so the
      // next show doesn't grow it round Tidy and Clear.
      let chipRest = E2EViewFrames.frame("strip.workspace", in: w)
      if chipRest == nil { ctx.log("no workspace chip in the strip (the rail beside it has the workspaces): no chip hover to check") }
      ctx.expect(E2EViewFrames.frame("strip.tidyClear", in: w) == nil, "at rest: no Tidy and Clear")
      @MainActor func moveOverChip() {
        guard let chip = chipRest,
              let move = NSEvent.mouseEvent(with: .mouseMoved, location: NSPoint(x: chip.midX, y: chip.midY), modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                            context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return }
        strip.row.mouseMoved(with: move)
      }
      Motion.developerFactor = 8
      StripTidyProbe.events = []
      try await slidesOut("its shortcut, slowed 8×", midway: moveOverChip) {
        withAppAnimation(.fastSnap) { app.layout.toggleLeftPanel(focusMode: false) }
      }

      // Shown again mid-slide: back from where it's drawn, at rest docked, with its words.
      withAppAnimation(.fastSnap) { app.layout.toggleLeftPanel(focusMode: false) }
      try await ctx.waitUntil("shown", timeout: 6) { app.layout.showLeftPanel && showing() >= 0.99 }
      try await self.waitViewAtRest(ctx, "the show's slowed spring landed", timeout: 6) { panel }
      // Showing lays nothing out in the row by itself: a held hover grew the chip at the row's next layout (a page
      // added, a title changed, the pointer crossing it), here laid out at once.
      strip.row.needsLayout = true
      strip.row.layoutSubtreeIfNeeded()
      try await self.waitViewAtRest(ctx, "row after layout", timeout: 3) { strip.row }
      ctx.log("the chip's hover across the slide: \(StripTidyProbe.events.suffix(6))")
      ctx.expect(E2EViewFrames.frame("strip.tidyClear", in: w) == nil,
                 "shown again with the pointer off it, the chip isn't grown round Tidy and Clear at the row's next layout")
      withAppAnimation(.fastSnap) { app.layout.toggleLeftPanel(focusMode: false) }
      try await ctx.waitUntil("hiding, part way out", timeout: 4) { !app.layout.showLeftPanel && showing() < 0.6 }
      // It turns from where it's drawn: the slide's way out runs on under the way back (both additive), so it goes on out
      // a little before it comes (about 1 % of its height a millisecond here, slowed 8×), never jumping between reads.
      var last = showing(), step: CGFloat = 0, lowest = last
      let turned = ProcessInfo.processInfo.systemUptime
      withAppAnimation(.fastSnap) { app.layout.toggleLeftPanel(focusMode: false) }
      while ProcessInfo.processInfo.systemUptime - turned < 0.6 {
        await ctx.sleep(0.005)
        let now = showing()
        step = max(step, abs(now - last))
        lowest = min(lowest, now)
        last = now
      }
      ctx.expect(step < 0.4, "shown mid-slide, it turns from where it's drawn, with no jump",
                 "largest change between reads \(Int(step * 100)) %, lowest \(Int(lowest * 100)) % showing")
      Motion.developerFactor = speedWas
      try await ctx.waitUntil("back, docked at the top", timeout: 6) {
        app.layout.showLeftPanel && showing() >= 0.99
          && (E2EViewFrames.frame("sidebar", in: w).map { abs($0.maxY - height) <= 1.5 } ?? false)
      }
      try await self.waitViewAtRest(ctx, "back, at rest", timeout: 6) { panel }
      let back = texts(panel).filter { drawn($0) && !$0.stringValue.isEmpty }.map(\.stringValue)
      ctx.expect(back.contains(DewAgentButton.ask) && back.count >= said.count, "back, it shows its words again", "\(back)")
      let offset = panel.layer.map { abs(($0.presentation() ?? $0).position.y - $0.position.y) } ?? -1
      ctx.expect(offset >= 0 && offset < 0.5, "back, it's drawn where it rests", "\(offset) pt off")

      // Into Focus by its own key, at the app's speed: the strip slides out on Focus's slower curve (`withFocusModeToggle`),
      // long enough to see at real speed, its words drawn all the way.
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      ctx.onCleanup { if app.focus.focusMode { env.run(.focusMode) } }
      try await slidesOut("Focus on") { env.run(.focusMode) }
      env.run(.focusMode)
      try await ctx.waitUntil("out of Focus, the strip is back", timeout: 6) { strip.isShownOnScreen && showing() >= 0.99 }
    }

    // Tidy and Clear in the workspace chip: a real pointer (HID events, as his) on the chip grows its capsule round them,
    // on Clear strikes through what it would close, off the chip they go and the row is as it was. Captures: top light,
    // top light on Clear, top dark, bottom light.
    s.test("sidebar at the top and bottom: the workspace chip grows round Tidy and Clear on hover, light and dark",
           timeout: 120, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let t = try await self.topStrip(ctx, tree: [("p", []), ("q", []), ("a", []), ("b", []), ("c", []), ("d", []), ("e", []),
                                                                 ("f", []), ("g", [])], folder: ["f", "g"])
      let (app, w, folder) = (t.app, t.w, t.folder)
      try await ctx.env.ensureForeground(w)
      guard CGPreflightPostEventAccess() else { try ctx.envBlocked("Mac cannot post HID events") }
      let previousScheme = app.preferences.colorScheme
      var favorites: [BrowserTab] = []
      ctx.onCleanup {
        app.colorScheme = previousScheme
        for tab in favorites { app.library.removeFavorite(tab) }
      }
      for (path, title) in [("/nav/a.html", "Nav A"), ("/nav/b.html", "Nav B"), ("/nav/c.html", "Nav C")] {
        if let tab = app.actions.addFavorite(url: try ctx.fixture(path), title: title, open: false) { favorites.append(tab) }
      }
      ctx.expect(favorites.count == 3, "three favorites", "\(favorites.count)")
      for name in ["p", "q"] { app.actions.togglePin(try t.page(name), notify: false) }
      try await self.sidebarAtRest(ctx, in: w)
      let content = try ctx.unwrap(w.contentView, "content")
      let (width, height) = (content.bounds.width, content.bounds.height)
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func strip() -> NSRect? { E2EViewFrames.frame("sidebar", in: w, pastLeftEdge: true) }
      let pillIDs = try ["p", "q", "a", "b", "c", "d", "e"].map { try t.page($0).id } + [folder.id]
      // What must not move at rest: the pills, +, the chip, ☰.
      let fixedIDs = pillIDs.map { "strip.pill.\($0.uuidString)" } + ["strip.newPage", "strip.workspace", "strip.allPages"]
      @MainActor func fixedFrames() -> [String: NSRect] {
        var out: [String: NSRect] = [:]
        for id in fixedIDs { if let f = frame(id) { out[id] = f } }
        return out
      }
      @MainActor func moved(_ a: [String: NSRect], _ b: [String: NSRect]) -> [String] {
        Set(a.keys).union(b.keys).sorted().filter { id in
          guard let x = a[id], let y = b[id] else { return true }
          return abs(x.minX - y.minX) > 0.5 || abs(x.minY - y.minY) > 0.5 || abs(x.width - y.width) > 0.5
        }
      }
      let screenTop = NSScreen.screens.first?.frame.maxY ?? 0
      let source = CGEventSource(stateID: .hidSystemState)
      @MainActor func point(_ p: NSPoint) async {
        let real = w.convertPoint(toScreen: p)
        E2ERealInput.post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: real.x, y: screenTop - real.y),
                mouseButton: .left))
        await ctx.sleep(0.05)
      }
      // A hand's move: a few steps from just off the target onto it.
      @MainActor func hover(_ p: NSPoint) async {
        for step in [8.0, 4.0, 0.0] { await point(NSPoint(x: p.x - step, y: p.y)) }
      }
      let away = NSPoint(x: (width / 2).rounded(), y: (height / 2).rounded())
      for (placement, scheme, onClear) in [(SidebarPlacement.top, ColorSchemeSetting.light, true), (.top, .dark, false), (.bottom, .light, false)] {
        let name = "tidy-\(placement == .top ? "top" : "bottom")-\(scheme.rawValue)"
        app.colorScheme = scheme
        app.sidebarPlacement = placement
        try await ctx.waitUntil("the strip in place (\(name))", timeout: 3) {
          guard let s = strip() else { return false }
          return Self.hasAppearance(w, dark: scheme == .dark)
            && (placement == .top ? abs(s.maxY - height) < 1 : abs(s.minY) < 1)
        }
        await point(away)
        try await self.sidebarAtRest(ctx, in: w)
        try await ctx.waitUntilSteady("rest frames (\(name))", timeout: 3) { fixedFrames() }
        StripTidyProbe.events = []
        ctx.expect(frame("strip.tidyClear") == nil, "\(name): no Tidy and Clear at rest")
        let rest = fixedFrames()
        let s = try ctx.unwrap(strip(), "the strip (\(name))")
        let chip = try ctx.unwrap(frame("strip.workspace"), "the workspace chip (\(name))")
        await hover(NSPoint(x: chip.midX.rounded(), y: chip.midY.rounded()))
        try await ctx.waitUntil("\(name): Tidy and Clear show", timeout: 3) { frame("strip.tidyClear") != nil }
        try await self.sidebarAtRest(ctx, in: w)
        try await ctx.waitUntilSteady("grown chip (\(name))", timeout: 3) { [frame("strip.workspace"), frame("strip.tidyClear")] }
        let pair = try ctx.unwrap(frame("strip.tidyClear"), "the pair (\(name))")
        let clear = try ctx.unwrap(frame("strip.clear"), "Clear (\(name))")
        let broom = frame("strip.tidy")
        ctx.log("\(name): pair \(NSStringFromRect(pair)), broom \(broom.map(NSStringFromRect) ?? "none"), clear \(NSStringFromRect(clear)), strip \(NSStringFromRect(s))")
        // On screen and whole: inside the window and the strip, Clear (and the broom) inside the pair.
        ctx.expect(pair.minX >= -0.5 && pair.maxX <= width + 0.5 && pair.minY >= -0.5 && pair.maxY <= height + 0.5,
                   "\(name): the pair inside the window", NSStringFromRect(pair))
        ctx.expect(pair.minY >= s.minY - 0.5 && pair.maxY <= s.maxY + 0.5 && pair.minX >= s.minX - 0.5 && pair.maxX <= s.maxX + 0.5,
                   "\(name): the pair inside the strip", "\(NSStringFromRect(pair)) in \(NSStringFromRect(s))")
        for part in [clear] + (broom.map { [$0] } ?? []) {
          ctx.expect(pair.insetBy(dx: -0.5, dy: -0.5).contains(part), "\(name): its buttons whole in it",
                     "\(NSStringFromRect(part)) in \(NSStringFromRect(pair))")
        }
        // The chip's grown capsule holds it; nothing else is over it: the pills, +, the buttons.
        let grown = try ctx.unwrap(frame("strip.workspace"), "the chip (\(name))")
        ctx.expect(grown.contains(pair), "\(name): the chip's capsule holds it", "\(NSStringFromRect(pair)) in \(NSStringFromRect(grown))")
        var others = pillIDs.compactMap { frame("strip.pill.\($0.uuidString)") }
        others += ["strip.newPage", "strip.allPages", "topbar.dewAgent"].compactMap { frame($0) }
        let over = others.filter { $0.insetBy(dx: 0.5, dy: 0.5).intersects(pair) }
        ctx.expect(over.isEmpty, "\(name): nothing overlaps it", over.map(NSStringFromRect).joined(separator: ", "))
        ctx.capture(w, name)
        if onClear {
          // On Clear: the pills it would close strike through (`hoveringCleanUp`).
          await hover(NSPoint(x: clear.midX.rounded(), y: clear.midY.rounded()))
          try await ctx.waitUntil("\(name): Clear's hover", timeout: 3) { app.sidebar.hoveringCleanUp }
          try await self.sidebarAtRest(ctx, in: w)
          ctx.capture(w, "\(name)-clear")
        }
        await point(away)
        try await ctx.waitUntil("\(name): gone off the chip", timeout: 3) { frame("strip.tidyClear") == nil }
        try await self.sidebarAtRest(ctx, in: w)
        try await ctx.waitUntilSteady("restored frames (\(name))", timeout: 3) { fixedFrames() }
        ctx.expect(!app.sidebar.hoveringCleanUp, "\(name): Clear's hover ends")
        let after = moved(rest, fixedFrames())
        ctx.expect(after.isEmpty, "\(name): the row back as it was at rest", after.joined(separator: ", "))
      }
      app.colorScheme = previousScheme
      app.sidebarPlacement = .top
    }

    // D55–D61: inline favorites well and docked rail share the column's scope, single-root empty gate, multi-root
    // selection clear, full-set rejection, occupied-tile reorder with haptics, stale Main highlight clear, and unfavorite
    // / cancel rules.
    s.test("sidebar at the top: favorites well and docked rail enforce scope, selection, tile reorder, unfavorite and cancel rules",
           timeout: 150, requires: [.shellDriver, .fixtures]) { ctx in
      let t = try await self.topStrip(ctx, tree: [("a", []), ("b", []), ("c", []), ("d", []), ("e", []), ("f", [])], folder: ["f"])
      let (app, w, ws, folder) = (t.app, t.w, t.workspace, t.folder)
      await ctx.classicSidebarSwitchShown()
      let wasRow = app.preferences.enableWorkspaceRow
      let priorFavorites = app.library.favorites(for: ws)
      for fav in priorFavorites { app.library.removeFavorite(fav) }
      var createdFavorites: [BrowserTab] = []
      var privateWS: Workspace?
      ctx.onCleanup {
        for fav in createdFavorites where fav.isFavorite { app.library.removeFavorite(fav) }
        for fav in app.library.favorites(for: ws) { app.library.removeFavorite(fav) }
        for fav in priorFavorites { app.library.insertFavorite(fav, in: ws.favoriteScope) }
        if let privateWS { app.actions.deleteWorkspace(privateWS, undoable: false) }
        ws.liveState.selection = []
        app.preferences.enableWorkspaceRow = wasRow
        app.workspaceRowSettingChanged()
      }
      @MainActor func setRowMode(_ on: Bool) async throws {
        app.preferences.enableWorkspaceRow = on
        app.workspaceRowSettingChanged()
        try await self.sidebarAtRest(ctx, in: w)
        try await ctx.waitUntilSteady("sidebar after row mode", timeout: 3) { E2EViewFrames.frame("sidebar", in: w) }
      }
      @MainActor func pill(_ id: UUID) -> NSRect? { E2EViewFrames.frame("strip.pill.\(id.uuidString)", in: w) }
      @MainActor func favTile(_ tab: BrowserTab) -> NSRect? { E2EViewFrames.frame("strip.favorite.\(tab.id.uuidString)", in: w) }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      let (a, b, c, d, e) = (try t.page("a"), try t.page("b"), try t.page("c"), try t.page("d"), try t.page("e"))

      // 1. Inline well mode: empty favorites well rejects multi-root selection (D55).
      try await setRowMode(true)
      ws.liveState.selection = [a, b]
      let aPill0 = try ctx.unwrap(pill(a.id), "a pill")
      let multiEmpty = await E2EDragGesture.begin(at: NSPoint(x: aPill0.midX, y: aPill0.midY), in: w)
      await multiEmpty.move(to: NSPoint(x: aPill0.midX + 14, y: aPill0.midY), duration: 0.1)
      try await ctx.waitUntil("D55: multi-root lifted", timeout: 3) { app.dragController.strip?.row.drag.isDragging == true }
      try await self.sidebarAtRest(ctx, in: w)
      ctx.expect(frame("strip.favorites.cell") == nil, "D55: empty favorites cell stays hidden for 2 selected roots")
      await multiEmpty.release()
      try await ctx.waitUntil("D55: multi-root ended", timeout: 3) { app.dragController.strip?.row.drag.showsDropAreas != true }
      try await self.sidebarAtRest(ctx, in: w)

      // 2. Single root onto empty favorites cell converts it (D55).
      ws.liveState.selection = []
      let aPill1 = try ctx.unwrap(pill(a.id), "a pill for single favorite")
      let single = await E2EDragGesture.begin(at: NSPoint(x: aPill1.midX, y: aPill1.midY), in: w)
      await single.move(to: NSPoint(x: aPill1.midX + 14, y: aPill1.midY), duration: 0.1)
      try await ctx.waitUntil("D55: empty favorites cell shows for single root", timeout: 3) { frame("strip.favorites.cell") != nil }
      let favCell = try ctx.unwrap(frame("strip.favorites.cell"), "favorites cell")
      await single.move(to: NSPoint(x: favCell.midX, y: favCell.midY), duration: 0.3)
      try await ctx.waitUntil("D55: favorites cell lights", timeout: 3) { StripPillDragProbe.overFavorites }
      await single.release()
      try await ctx.waitUntil("D55: a becomes a favorite", timeout: 3) { a.isFavorite && favTile(a) != nil }
      createdFavorites.append(a)
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("a tile and b pill", timeout: 3) { [favTile(a), pill(b.id)] }

      // 3. Nonempty inline well accepts multi-root selection, converts only lifted page and clears ALL selection (D56).
      ws.liveState.selection = [b, c]
      let bPill = try ctx.unwrap(pill(b.id), "b pill")
      let aTile = try ctx.unwrap(favTile(a), "a favorite tile")
      let multiNonEmpty = await E2EDragGesture.begin(at: NSPoint(x: bPill.midX, y: bPill.midY), in: w)
      await multiNonEmpty.move(to: NSPoint(x: bPill.midX + 14, y: bPill.midY), duration: 0.1)
      await multiNonEmpty.move(to: NSPoint(x: aTile.midX, y: aTile.midY), duration: 0.35)
      try await ctx.waitUntil("D56: nonempty inline well lights for multi-root drag", timeout: 3) { StripPillDragProbe.overFavorites }
      await multiNonEmpty.release()
      try await ctx.waitUntil("D56: b becomes favorite and selection clears", timeout: 3) {
        b.isFavorite && !c.isFavorite && ws.liveState.selection.isEmpty
      }
      createdFavorites.append(b)
      try await self.sidebarAtRest(ctx, in: w)

      // 4. Full set (6 favorites) rejects dropping a 7th page onto the inline well (D56).
      var extras: [BrowserTab] = []
      for i in 1...4 {
        if let tab = app.actions.addFavorite(url: try ctx.fixture("/nav/a.html"), title: "Extra \(i)", open: false) {
          extras.append(tab)
          createdFavorites.append(tab)
        }
      }
      ctx.expectEqual(app.library.favorites(for: ws).count, 6, "full favorites set")
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("full well frames", timeout: 3) { [pill(c.id), favTile(a)] }
      let cPillFull = try ctx.unwrap(pill(c.id), "c pill with full favorites")
      let wellTileFull = try ctx.unwrap(favTile(a), "well tile with full favorites")
      let fullDrag = await E2EDragGesture.begin(at: NSPoint(x: cPillFull.midX, y: cPillFull.midY), in: w)
      await fullDrag.move(to: NSPoint(x: cPillFull.midX + 14, y: cPillFull.midY), duration: 0.1)
      await fullDrag.move(to: NSPoint(x: wellTileFull.midX, y: wellTileFull.midY), duration: 0.3)
      await ctx.sleep(0.2)
      ctx.expect(!StripPillDragProbe.overFavorites, "D56: full favorites well does not light")
      await fullDrag.release()
      try await ctx.waitUntil("D56: full drag ended", timeout: 3) { app.dragController.strip?.row.drag.showsDropAreas != true }
      ctx.expect(!c.isFavorite && app.library.favorites(for: ws).count == 6, "D56: 7th page rejected on full set")
      for tab in extras.dropFirst() { app.library.removeFavorite(tab) }
      try await self.sidebarAtRest(ctx, in: w)

      // 5. Well re-entry clears stale Main highlight and reorders with haptic; active favorite stays active (D57, D60).
      let f3 = extras[0]
      let allMain = [c, d, e]
      for page in allMain { app.actions.togglePin(page, notify: false) }
      app.actions.setPinned(true, for: folder)
      app.actions.goToFavorite(a)
      try await ctx.waitUntil("active favorite is a", timeout: 3) { app.activeFavorite === a && favTile(a) != nil && favTile(f3) != nil }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("inline well tiles", timeout: 3) { [favTile(a), favTile(f3)] }
      let aTile2 = try ctx.unwrap(favTile(a), "a tile in inline well")
      let f3Tile = try ctx.unwrap(favTile(f3), "last tile in inline well")
      let hapticsBefore = app.dragController.hapticCount
      let stripDrag = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
      let favOrderDrag = await E2EDragGesture.begin(at: NSPoint(x: aTile2.midX, y: aTile2.midY), in: w)
      await favOrderDrag.move(to: NSPoint(x: aTile2.midX + 14, y: aTile2.midY), duration: 0.1)
      try await ctx.waitUntil("D60: empty Main cell shows while dragging favorite", timeout: 3) { frame("strip.main.cell") != nil }
      let mainCell = try ctx.unwrap(frame("strip.main.cell"), "main cell")
      await favOrderDrag.move(to: NSPoint(x: mainCell.midX, y: mainCell.midY), duration: 0.3)
      try await ctx.waitUntil("D60: Main cell lights for favorite", timeout: 3) { stripDrag.overMainCell }
      // Return to the well onto f3's tile: Main highlight must clear, haptic ticks, and release commits reorder (D57).
      await favOrderDrag.move(to: NSPoint(x: f3Tile.midX, y: f3Tile.midY), duration: 0.3)
      try await ctx.waitUntil("D57: returning to well clears overMainCell", timeout: 3) {
        stripDrag.overFavoriteWell && !stripDrag.overMainCell
      }
      ctx.expect(app.dragController.hapticCount > hapticsBefore, "D57: inline favorite reorder fires haptic")
      await favOrderDrag.release()
      try await ctx.waitUntil("D57: a reordered to end of inline well", timeout: 3) {
        app.library.favorites(for: ws).last === a && a.isFavorite
      }
      // Restore pins on c, d, e, folder for remaining checks.
      for page in allMain { app.actions.togglePin(page, notify: false) }
      app.actions.setPinned(false, for: folder)
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("f3 tile", timeout: 3) { favTile(f3) }

      // 6. Drag inline favorite onto empty Side cell (D60), folder pill (D59), and cancel over page content (D61).
      let f3TileCancel = try ctx.unwrap(favTile(f3), "f3 tile for cancel")
      let favCancel = await E2EDragGesture.begin(at: NSPoint(x: f3TileCancel.midX, y: f3TileCancel.midY), in: w)
      await favCancel.move(to: NSPoint(x: f3TileCancel.midX + 14, y: f3TileCancel.midY), duration: 0.1)
      await favCancel.move(to: NSPoint(x: f3TileCancel.midX + 20, y: f3TileCancel.midY - 140), duration: 0.3)
      await favCancel.release()
      try await ctx.waitUntil("D61: favorite cancel ended", timeout: 3) { !app.sidebar.isDragging && !stripDrag.showsDropAreas }
      ctx.expect(f3.isFavorite, "D61: releasing favorite over page content leaves it a favorite")

      let bTileSide = try ctx.unwrap(favTile(b), "b tile for Side cell")
      let toSide = await E2EDragGesture.begin(at: NSPoint(x: bTileSide.midX, y: bTileSide.midY), in: w)
      await toSide.move(to: NSPoint(x: bTileSide.midX + 14, y: bTileSide.midY), duration: 0.1)
      try await ctx.waitUntil("D60: Side cell shows for favorite", timeout: 3) { frame("strip.side.cell") != nil }
      let sideCell = try ctx.unwrap(frame("strip.side.cell"), "side cell")
      await toSide.move(to: NSPoint(x: sideCell.midX, y: sideCell.midY), duration: 0.35)
      try await ctx.waitUntil("D60: Side cell lights for favorite", timeout: 3) { stripDrag.overSideCell }
      await toSide.release()
      try await ctx.waitUntil("D60: b unfavorited into Side", timeout: 3) { !b.isFavorite && b.displayInSideView }
      app.actions.sendPagesAcross([b], toSide: false)
      if app.rightPanel.showing { app.rightPanel.showing = false }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("f3 tile for folder", timeout: 3) { favTile(f3) }

      let f3TileFolder = try ctx.unwrap(favTile(f3), "f3 tile for folder")
      let toFolder = await E2EDragGesture.begin(at: NSPoint(x: f3TileFolder.midX, y: f3TileFolder.midY), in: w)
      await toFolder.move(to: NSPoint(x: f3TileFolder.midX + 14, y: f3TileFolder.midY), duration: 0.1)
      try await ctx.waitUntil("D59: favorite lifted", timeout: 3) { stripDrag.isDragging && pill(folder.id) != nil }
      try await self.sidebarAtRest(ctx, in: w)
      // Re-read after lift and again once the strip drop slot opens (which shifts the folder pill right).
      let folderPill = try ctx.unwrap(pill(folder.id), "folder pill")
      await toFolder.move(to: NSPoint(x: folderPill.midX, y: folderPill.midY), duration: 0.3)
      try await ctx.waitUntilSteady("folder pill after slot", timeout: 3) { pill(folder.id) }
      let folderNow = try ctx.unwrap(pill(folder.id), "folder pill after slot")
      await toFolder.move(to: NSPoint(x: folderNow.midX, y: folderNow.midY), duration: 0.2)
      try await ctx.waitUntil("D59: folder pill targets dragged favorite", timeout: 3) {
        stripDrag.target == .folder(folder)
      }
      await toFolder.release()
      try await ctx.waitUntil("D59: f3 unfavorited into folder", timeout: 3) { !f3.isFavorite && f3.folderID == folder.id }
      try await self.sidebarAtRest(ctx, in: w)

      // 7. Private workspace rejects adding a private page to shared favorites and unfavoriting shared favorite (D55, D58).
      let pws = app.actions.createPrivateWorkspace(goTo: true)
      privateWS = pws
      let pTab = try ctx.unwrap(app.actions.createTab(in: pws, url: try ctx.fixture("/nav/b.html"), switchToTab: true), "private page")
      try await ctx.waitUntil("private page pill and shared favorite shown", timeout: 3) {
        pill(pTab.id) != nil && favTile(a) != nil
      }
      try await self.sidebarAtRest(ctx, in: w)
      let pPill = try ctx.unwrap(pill(pTab.id), "private page pill")
      let pFavTile = try ctx.unwrap(favTile(a), "shared favorite in private workspace")
      let privDrag = await E2EDragGesture.begin(at: NSPoint(x: pPill.midX, y: pPill.midY), in: w)
      await privDrag.move(to: NSPoint(x: pPill.midX + 14, y: pPill.midY), duration: 0.1)
      await privDrag.move(to: NSPoint(x: pFavTile.midX, y: pFavTile.midY), duration: 0.3)
      await ctx.sleep(0.2)
      ctx.expect(!StripPillDragProbe.overFavorites, "D55: private workspace page cannot target shared favorites")
      await privDrag.release()
      try await ctx.waitUntil("D55: private drag ended", timeout: 3) { !stripDrag.showsDropAreas }
      ctx.expect(!pTab.isFavorite, "D55: private page stays out of favorites")
      let privUnfav = await E2EDragGesture.begin(at: NSPoint(x: pFavTile.midX, y: pFavTile.midY), in: w)
      await privUnfav.move(to: NSPoint(x: pFavTile.midX + 14, y: pFavTile.midY), duration: 0.1)
      await privUnfav.move(to: NSPoint(x: pPill.midX, y: pPill.midY), duration: 0.3)
      await privUnfav.release()
      try await ctx.waitUntil("D58: private unfavorite ended", timeout: 3) { !stripDrag.showsDropAreas }
      ctx.expect(a.isFavorite, "D58: shared favorite cannot unfavorite into private workspace")
      app.actions.goToWorkspace(ws)
      try await ctx.waitUntil("back in ws", timeout: 3) { app.currentWorkspace === ws }
      try await self.sidebarAtRest(ctx, in: w)

      // 8. Docked rail mode: multi-root onto nonempty rail favorites (D56), vertical rail reorder (D57), and rail
      // favorite dragged onto top strip to unfavorite (D58) + cancel outside (D61).
      try await setRowMode(false)
      try await ctx.waitUntil("rail shows favorites", timeout: 3) {
        frame("sidebar.rail") != nil && favTile(a) != nil && app.sidebar.dropFrames.favorites != nil
      }
      // Multi-root onto nonempty rail favorites: converts lifted page and clears selection (D56).
      ws.liveState.selection = [c, d]
      let cPillRail = try ctx.unwrap(pill(c.id), "c pill in rail mode")
      let aRailTile = try ctx.unwrap(favTile(a), "a rail tile")
      let railMulti = await E2EDragGesture.begin(at: NSPoint(x: cPillRail.midX, y: cPillRail.midY), in: w)
      await railMulti.move(to: NSPoint(x: aRailTile.midX, y: aRailTile.midY), duration: 0.4)
      try await ctx.waitUntil("D56: nonempty rail favorites accepts multi-root drag", timeout: 3) {
        app.sidebar.tabDrag?.hoveredTarget == .favorites
      }
      await railMulti.release()
      try await ctx.waitUntil("D56: c becomes favorite via rail and selection clears", timeout: 3) {
        c.isFavorite && !d.isFavorite && ws.liveState.selection.isEmpty
      }
      createdFavorites.append(c)
      // Add a 3rd favorite so rail reorder is unambiguous.
      if let z = app.actions.addFavorite(url: try ctx.fixture("/nav/c.html"), title: "Rail Z", open: false) {
        createdFavorites.append(z)
      }
      try await ctx.waitUntil("rail shows at least 3 favorites", timeout: 3) {
        let f = app.library.favorites(for: ws)
        return f.count >= 3 && favTile(f[0]) != nil && favTile(f[f.count - 1]) != nil
      }
      try await self.taggedAtRest(ctx, "sidebar.rail", in: w)
      let railFavs = app.library.favorites(for: ws)
      ctx.expect(railFavs.count >= 3, "at least 3 rail favorites", "\(railFavs.count)")
      let rFirst = railFavs[0], rLast = railFavs[railFavs.count - 1]
      let rFirstFrame = try ctx.unwrap(favTile(rFirst), "first rail favorite")
      let rLastFrame = try ctx.unwrap(favTile(rLast), "last rail favorite")
      let railOrderBefore = railFavs.map(\.id)
      let railHaptics = app.dragController.hapticCount
      let railReorder = await E2EDragGesture.begin(at: NSPoint(x: rFirstFrame.midX, y: rFirstFrame.midY), in: w)
      await railReorder.move(to: NSPoint(x: rFirstFrame.midX, y: rFirstFrame.midY - 14), duration: 0.1)
      try await ctx.waitUntil("D57: rail favorite drag started", timeout: 3) { app.sidebar.favoriteDrag != nil }
      await railReorder.move(to: NSPoint(x: rLastFrame.midX, y: rLastFrame.midY), duration: 0.35)
      try await self.taggedAtRest(ctx, "sidebar.rail", in: w)
      await railReorder.release()
      let expectedRailOrder = Array(railOrderBefore.dropFirst()) + [railOrderBefore[0]]
      try await ctx.waitUntil("D57: rail favorite reordered vertically", timeout: 3) {
        app.library.favorites(for: ws).map(\.id) == expectedRailOrder
      }
      ctx.expect(app.dragController.hapticCount > railHaptics, "D57: rail favorite reorder fired haptic")
      try await self.taggedAtRest(ctx, "sidebar.rail", in: w)
      try await ctx.waitUntilSteady("rail tile to cancel", timeout: 3) { favTile(rLast) }

      // Rail favorite dragged onto page content cancels (D61).
      let rCancelFrame = try ctx.unwrap(favTile(rLast), "rail tile to cancel")
      let railCancel = await E2EDragGesture.begin(at: NSPoint(x: rCancelFrame.midX, y: rCancelFrame.midY), in: w)
      await railCancel.move(to: NSPoint(x: rCancelFrame.midX + 16, y: rCancelFrame.midY), duration: 0.1)
      await railCancel.move(to: NSPoint(x: rCancelFrame.midX + 200, y: rCancelFrame.midY - 80), duration: 0.3)
      await railCancel.release()
      try await ctx.waitUntil("D61: rail favorite cancel ended", timeout: 3) { app.sidebar.favoriteDrag == nil && !app.sidebar.isDragging }
      ctx.expect(rLast.isFavorite, "D61: rail favorite released over page stays favorite")

      // Rail favorite dragged onto top strip pills unfavorites there (D58).
      let rOutFrame = try ctx.unwrap(favTile(c), "c rail tile")
      let railOut = await E2EDragGesture.begin(at: NSPoint(x: rOutFrame.midX, y: rOutFrame.midY), in: w)
      await railOut.move(to: NSPoint(x: rOutFrame.midX + 16, y: rOutFrame.midY), duration: 0.1)
      try await ctx.waitUntil("D58: rail favorite drag started", timeout: 3) { app.sidebar.favoriteDrag != nil }
      try await self.sidebarAtRest(ctx, in: w)
      let dPillRail = try ctx.unwrap(pill(d.id), "d pill for rail unfavorite")
      await railOut.move(to: NSPoint(x: dPillRail.midX, y: dPillRail.midY), duration: 0.4)
      try await ctx.waitUntil("D58: strip slot opens for dragged rail favorite", timeout: 3) {
        frame("strip.dropSlot") != nil
      }
      await railOut.release()
      try await ctx.waitUntil("D58: c unfavorited onto strip from rail", timeout: 3) { !c.isFavorite && c.workspace === ws }
    }

    // D75: the page's title dragged into strip targets. In front: the main window's title takes no first click, so in a
    // window that isn't key a press on it only makes the window key and carries nothing (as the page address specs,
    // which drag the title too).
    s.test("sidebar at the top: title drag onto strip pins on the pin cell, files into a folder's pill, and opens no mini-window outside the window",
           timeout: 90, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let t = try await self.topStrip(ctx, tree: [("a", []), ("b", []), ("f", [])], folder: ["f"])
      let (app, w, ws, folder) = (t.app, t.w, t.workspace, t.folder)
      let wasRow = app.preferences.enableWorkspaceRow
      let content = try ctx.unwrap(w.contentView, "content view")
      let a = try t.page("a")
      ctx.onCleanup {
        if a.liveState.miniWindowID != nil { app.effects.returnFromMiniWindow(a) }
        if a.pinned { app.actions.togglePin(a, notify: false) }
        app.rightPanel.showHover = false
        app.rightPanel.showing = false
        app.preferences.enableWorkspaceRow = wasRow
        app.workspaceRowSettingChanged()
      }
      app.preferences.enableWorkspaceRow = true
      app.workspaceRowSettingChanged()
      app.actions.goToTab(a)
      try await ctx.waitUntil("a is shown in Main", timeout: 3) { ws.primaryTab === a }
      if app.rightPanel.showing { app.rightPanel.showing = false }
      try await self.sidebarAtRest(ctx, in: w)
      @MainActor func pill(_ id: UUID) -> NSRect? { E2EViewFrames.frame("strip.pill.\(id.uuidString)", in: w) }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      let height = content.bounds.height

      // D75: drag page title from TitlePill onto top strip (pin cell, folder pill) and outside window (canceled).
      try await ctx.waitUntilSteady("a's title", timeout: 3) { frame("topbar.title.\(a.id.uuidString)") }
      let titleFrame = try ctx.unwrap(frame("topbar.title.\(a.id.uuidString)"), "a's title")
      let titleToPin = await E2EDragGesture.begin(at: NSPoint(x: titleFrame.midX, y: titleFrame.midY), in: w)
      await titleToPin.move(to: NSPoint(x: titleFrame.midX + 10, y: titleFrame.midY), duration: 0.1)
      try await ctx.waitUntil("D75: title drag started and strip shows pin cell", timeout: 3) {
        app.sidebar.addressDragTabID == a.id && frame("strip.pin.cell") != nil
      }
      let pinCell = try ctx.unwrap(frame("strip.pin.cell"), "strip pin cell")
      await titleToPin.move(to: NSPoint(x: pinCell.midX, y: pinCell.midY), duration: 0.35)
      try await ctx.waitUntil("D75: strip pin cell lights for title drag", timeout: 3) {
        app.dragController.strip?.row.drag.overPin == true
      }
      await titleToPin.release()
      try await ctx.waitUntil("D75: title drop pinned a", timeout: 3) { a.pinned && !app.sidebar.isDragging }
      app.actions.togglePin(a, notify: false)
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("a's title for folder", timeout: 3) { frame("topbar.title.\(a.id.uuidString)") }

      let titleFrame2 = try ctx.unwrap(frame("topbar.title.\(a.id.uuidString)"), "a's title for folder")
      let titleToFolder = await E2EDragGesture.begin(at: NSPoint(x: titleFrame2.midX, y: titleFrame2.midY), in: w)
      await titleToFolder.move(to: NSPoint(x: titleFrame2.midX + 10, y: titleFrame2.midY), duration: 0.1)
      try await ctx.waitUntil("D75: title drag started for folder", timeout: 3) { app.sidebar.addressDragTabID == a.id && pill(folder.id) != nil }
      try await self.sidebarAtRest(ctx, in: w)
      let folderPill = try ctx.unwrap(pill(folder.id), "folder pill")
      await titleToFolder.move(to: NSPoint(x: folderPill.midX, y: folderPill.midY), duration: 0.3)
      try await ctx.waitUntilSteady("folder pill after slot", timeout: 3) { pill(folder.id) }
      let folderNow = try ctx.unwrap(pill(folder.id), "folder pill after slot")
      await titleToFolder.move(to: NSPoint(x: folderNow.midX, y: folderNow.midY), duration: 0.2)
      try await ctx.waitUntil("D75: folder pill targets dragged title", timeout: 3) {
        app.dragController.strip?.row.drag.target == .folder(folder)
      }
      await titleToFolder.release()
      try await ctx.waitUntil("D75: title drop filed a into folder", timeout: 3) { a.folderID == folder.id }
      app.actions.takeOutOfFolder([a])
      app.actions.goToTab(a)
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("a's title for outside", timeout: 3) { frame("topbar.title.\(a.id.uuidString)") }

      // Title dragged outside the window cancels with no mini-window (D73/D75).
      let titleFrame3 = try ctx.unwrap(frame("topbar.title.\(a.id.uuidString)"), "a's title for outside")
      let titleOutside = await E2EDragGesture.begin(at: NSPoint(x: titleFrame3.midX, y: titleFrame3.midY), in: w)
      await titleOutside.move(to: NSPoint(x: titleFrame3.midX + 10, y: titleFrame3.midY), duration: 0.1)
      await titleOutside.move(to: NSPoint(x: titleFrame3.midX, y: height + 30), duration: 0.3)
      await titleOutside.release()
      try await ctx.waitUntil("D73/D75: title outside drag ended", timeout: 3) { !app.sidebar.isDragging }
      ctx.expect(a.liveState.miniWindowID == nil, "D73/D75: title dragged outside opens no mini-window")
    }

    // D69–D72, D77–D78: near-strip pane & Attach-to cards, last-Side closure, pair replacement + undo,
    // window-edge tear-out (top/right/bottom + 4-root confirmation + canceled non-page exterior drops),
    // and native URL/file drops (including Agents and outside-list rejection). The title's drags are D75's, above.
    s.test("sidebar at the top and bottom: pane cards, attach-to, window-edge tear-out, and native URL drops",
           timeout: 180, requires: [.shellDriver, .fixtures]) { ctx in
      let t = try await self.topStrip(ctx, tree: [("a", []), ("b", []), ("c", []), ("d", []), ("e", []), ("f", [])], folder: ["f"])
      let (app, w, ws, folder) = (t.app, t.w, t.workspace, t.folder)
      await ctx.classicSidebarSwitchShown()
      let wasRow = app.preferences.enableWorkspaceRow
      let content = try ctx.unwrap(w.contentView, "content view")
      let (a, b, c, d, e) = (try t.page("a"), try t.page("b"), try t.page("c"), try t.page("d"), try t.page("e"))
      let allPages = [a, b, c, d, e]
      var extraFav: BrowserTab?
      ctx.onCleanup {
        for tab in allPages where tab.liveState.miniWindowID != nil { app.effects.returnFromMiniWindow(tab) }
        if let extraFav, extraFav.isFavorite { app.library.removeFavorite(extraFav) }
        if !app.modals.all.isEmpty { app.modals.dismiss() }
        ws.liveState.selection = []
        app.rightPanel.showHover = false
        app.rightPanel.showing = false
        app.preferences.enableWorkspaceRow = wasRow
        app.workspaceRowSettingChanged()
      }
      app.preferences.enableWorkspaceRow = true
      app.workspaceRowSettingChanged()
      app.actions.goToTab(a)
      try await ctx.waitUntil("a is shown in Main", timeout: 3) { ws.primaryTab === a }
      if app.rightPanel.showing { app.rightPanel.showing = false }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("b pill", timeout: 3) { E2EViewFrames.frame("strip.pill.\(b.id.uuidString)", in: w) }

      @MainActor func pill(_ id: UUID) -> NSRect? { E2EViewFrames.frame("strip.pill.\(id.uuidString)", in: w) }
      @MainActor func stripFrame() -> NSRect? { E2EViewFrames.frame("sidebar", in: w, pastLeftEdge: true) }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      let height = content.bounds.height
      let width = content.bounds.width

      // 1. D71 + D69 + T2: lifting b locally on top strip IMMEDIATELY shows Attach-to (pairCard) + Side Page (splitScreen);
      // dragging only 18 pt below strip (< 40 pt intoPageDistance) hands off immediately, and dragging back onto strip
      // reclaims cleanly without duplicate commit.
      let bPill0 = try ctx.unwrap(pill(b.id), "b pill")
      let sTop = try ctx.unwrap(stripFrame(), "top strip")
      let nearY = sTop.minY - 18  // 18 pt below top strip: inside 8..40 pt near-strip band!
      let attachDrag = await E2EDragGesture.begin(at: NSPoint(x: bPill0.minX + 16, y: bPill0.midY), in: w)
      await attachDrag.move(to: NSPoint(x: bPill0.minX + 28, y: bPill0.midY), duration: 0.1)
      try await ctx.waitUntil("D71: pairCard and splitScreen appear immediately before handoff", timeout: 3) {
        app.sidebar.dropFrames.pairCard != nil && app.sidebar.dropFrames.splitScreen != nil && !app.sidebar.isDragging
      }
      let pairRect = try ctx.unwrap(app.sidebar.dropFrames.pairCard, "pairCard")
      let sideRect = try ctx.unwrap(app.sidebar.dropFrames.splitScreen, "splitScreen")
      // First touch hover Side card in near-strip band, then return to strip (T2 reclaim), then move to Attach-to.
      await attachDrag.move(to: NSPoint(x: sideRect.midX, y: nearY), duration: 0.25)
      try await ctx.waitUntil("D69: near-strip Side card hands off and lights", timeout: 3) {
        app.sidebar.tabDrag?.hoveredTarget == .splitScreen(toSide: true)
      }
      await attachDrag.move(to: NSPoint(x: bPill0.midX, y: sTop.midY), duration: 0.25)
      try await ctx.waitUntil("T2: returning to strip reclaims ownership cleanly", timeout: 3) {
        !app.sidebar.isDragging && app.dragController.strip?.row.drag.isDragging == true
      }
      // Now drop onto Attach-to in the near-strip band (left of Side card).
      let pairX = (pairRect.minX + sideRect.minX) / 2
      await attachDrag.move(to: NSPoint(x: pairX, y: nearY), duration: 0.25)
      try await ctx.waitUntil("D71: Attach-to hands off in near-strip band and lights", timeout: 3) {
        app.sidebar.tabDrag?.hoveredTarget == .pairWithMain
      }
      await attachDrag.release()
      try await ctx.waitUntil("D71: b attached to a", timeout: 3) { ws.attachedSide(of: a) === b }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("c pill", timeout: 3) { pill(c.id) }

      // Replace b with c on Attach-to, then Undo restores b (D71).
      let cPill = try ctx.unwrap(pill(c.id), "c pill for pair replacement")
      let replaceDrag = await E2EDragGesture.begin(at: NSPoint(x: cPill.minX + 16, y: cPill.midY), in: w)
      await replaceDrag.move(to: NSPoint(x: cPill.minX + 28, y: cPill.midY), duration: 0.1)
      try await ctx.waitUntil("D71: pairCard appears with split open", timeout: 3) { app.sidebar.dropFrames.pairCard != nil }
      let openPair = try ctx.unwrap(app.sidebar.dropFrames.pairCard, "open pairCard")
      await replaceDrag.move(to: NSPoint(x: openPair.midX, y: nearY), duration: 0.25)
      try await ctx.waitUntil("D71: pairCard lights for replacement", timeout: 3) { app.sidebar.tabDrag?.hoveredTarget == .pairWithMain }
      await replaceDrag.release()
      try await ctx.waitUntil("D71: c replaced b as a's partner, b became loose", timeout: 3) {
        ws.attachedSide(of: a) === c && b.attachedToID == nil
      }
      app.undo()
      try await ctx.waitUntil("D71: undo restored b attached to a", timeout: 3) { ws.attachedSide(of: a) === b && c.attachedToID == nil }
      // Move b from paired to loose Side so we can test D70 (Side -> Main card in near-strip band closes last-Side split).
      app.actions.detach(b)
      app.actions.toggleTabInSideView(b)
      try await ctx.waitUntil("b is loose Side page", timeout: 3) {
        b.displayInSideView && b.attachedToID == nil && app.rightPanel.showing && pill(b.id) != nil
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("b Side pill", timeout: 3) { pill(b.id) }

      // 2. D70: loose Side page dragged 18 pt below strip onto Main card moves to Main and closes split.
      let bSidePill = try ctx.unwrap(pill(b.id), "b Side pill")
      let toMainDrag = await E2EDragGesture.begin(at: NSPoint(x: bSidePill.minX + 16, y: bSidePill.midY), in: w)
      await toMainDrag.move(to: NSPoint(x: bSidePill.minX + 28, y: bSidePill.midY), duration: 0.1)
      try await ctx.waitUntil("D70: mainCard appears immediately for Side pill", timeout: 3) { app.sidebar.dropFrames.mainCard != nil }
      let mainCard = try ctx.unwrap(app.sidebar.dropFrames.mainCard, "mainCard")
      await toMainDrag.move(to: NSPoint(x: mainCard.midX, y: nearY), duration: 0.25)
      try await ctx.waitUntil("D70: mainCard lights in near-strip band", timeout: 3) {
        app.sidebar.tabDrag?.hoveredTarget == .splitScreen(toSide: false)
      }
      await toMainDrag.release()
      try await ctx.waitUntil("D70: b returned to Main and last-Side split closed", timeout: 3) {
        !b.displayInSideView && !app.rightPanel.showing
      }
      app.actions.goToTab(a)
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("d pill", timeout: 3) { pill(d.id) }

      // 4. D72 & D73: direct window-edge tear-out (top edge, right edge, bottom edge at bottom strip, 4-root confirmation,
      // and folder/favorite exterior cancel).
      let dPill = try ctx.unwrap(pill(d.id), "d pill for top-edge tear-out")
      let topOut = await E2EDragGesture.begin(at: NSPoint(x: dPill.midX, y: dPill.midY), in: w)
      await topOut.move(to: NSPoint(x: dPill.midX, y: height + 24), duration: 0.25)
      try await ctx.waitUntil("D72: dragging straight out top edge hands off as outside window", timeout: 3) {
        app.sidebar.tabDrag?.isOutsideWindow == true
      }
      await topOut.release()
      try await ctx.waitUntil("D72: top-edge tear-out opens mini-window", timeout: 5) { d.liveState.miniWindowID != nil }
      app.effects.returnFromMiniWindow(d)
      try await ctx.waitUntil("d returned from mini-window", timeout: 4) { d.liveState.miniWindowID == nil }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("e pill", timeout: 3) { pill(e.id) }

      // Right edge tear-out (D72).
      let ePill = try ctx.unwrap(pill(e.id), "e pill for right-edge tear-out")
      let rightOut = await E2EDragGesture.begin(at: NSPoint(x: ePill.midX, y: ePill.midY), in: w)
      await rightOut.move(to: NSPoint(x: width + 24, y: ePill.midY), duration: 0.25)
      try await ctx.waitUntil("D72: dragging straight out right edge marks outside window", timeout: 3) {
        app.sidebar.tabDrag?.isOutsideWindow == true
      }
      await rightOut.release()
      try await ctx.waitUntil("D72: right-edge tear-out opens mini-window", timeout: 5) { e.liveState.miniWindowID != nil }
      app.effects.returnFromMiniWindow(e)
      try await ctx.waitUntil("e returned from mini-window", timeout: 4) { e.liveState.miniWindowID == nil }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("b pill for 4-root", timeout: 3) { pill(b.id) }

      // 4 selected roots dragged out top edge -> confirmation modal instead of opening 4 immediately (D72).
      ws.liveState.selection = [a, b, c, d]
      let bPill4 = try ctx.unwrap(pill(b.id), "b pill for 4-root confirmation")
      let fourOut = await E2EDragGesture.begin(at: NSPoint(x: bPill4.midX, y: bPill4.midY), in: w)
      await fourOut.move(to: NSPoint(x: bPill4.midX, y: height + 24), duration: 0.25)
      try await ctx.waitUntil("D72: 4-root drag outside window", timeout: 3) { app.sidebar.tabDrag?.isOutsideWindow == true }
      await fourOut.release()
      try await ctx.waitUntil("D72: >3 roots asks confirmation instead of popping all immediately", timeout: 3) {
        app.modals.all.contains { if case .confirmation(let req) = $0 { return req.title == "Open mini-windows" }; return false }
      }
      ctx.expect([a, b, c, d].allSatisfy { $0.liveState.miniWindowID == nil }, "D72: none popped before confirm")
      app.modals.dismiss()
      ws.liveState.selection = []
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("folder pill for outside", timeout: 3) { pill(folder.id) }

      // Folder pill, populated divider & favorite tile dragged straight out top edge: groups present the shared
      // exterior mini-window preview shape and all cancel with zero mini-windows (D73).
      let fPage = try t.page("f")
      let folderOutPill = try ctx.unwrap(pill(folder.id), "folder pill for outside")
      let folderOut = await E2EDragGesture.begin(at: NSPoint(x: folderOutPill.midX, y: folderOutPill.midY), in: w)
      await folderOut.move(to: NSPoint(x: folderOutPill.midX, y: height + 24), duration: 0.25)
      try await ctx.waitUntil("F12: populated folder shows shared exterior mini-window preview", timeout: 3) {
        app.sidebar.tabDrag?.draggedFolder === folder && app.sidebar.tabDrag?.isOutsideWindow == true
          && app.dragController.panel?.isVisible == true && app.dragController.panel?.showsMiniWindowPreview == true
      }
      await folderOut.release()
      try await ctx.waitUntil("F12: folder exterior release finishes cleanly", timeout: 3) {
        !app.sidebar.isDragging && app.dragController.strip?.row.drag.showsDropAreas != true
      }
      try await self.sidebarAtRest(ctx, in: w)
      ctx.expect(ws.folders.contains { $0.id == folder.id } && fPage.liveState.miniWindowID == nil,
                 "D73/F12: folder stays in workspace with zero mini-windows after exterior release")

      let extDiv = try ctx.unwrap(app.actions.createDivider(with: [fPage], in: folder), "populated divider for F12")
      app.actions.renameDivider(extDiv, as: "ExtDiv")
      app.sidebar.renamingFolderItemID = nil
      @MainActor func findDividerHeader(_ divider: PageDivider) -> NSRect? {
        func all(_ v: NSView) -> [StripPagesList.DividerHeader] {
          (v as? StripPagesList.DividerHeader).map { [$0] } ?? v.subviews.flatMap(all)
        }
        return all(content).first { $0.divider === divider && $0.alphaValue > 0 && !$0.isHiddenOrHasHiddenAncestor }
          .map { $0.convert($0.bounds, to: nil) }.flatMap { $0.height > 1 ? $0 : nil }
      }
      app.sidebar.stripDropDown = folder.id
      try await ctx.waitUntil("F12: drawer open showing divider heading", timeout: 3) {
        frame("strip.drawer") != nil && findDividerHeader(extDiv) != nil
      }
      try await self.taggedAtRest(ctx, "strip.drawer", in: w)
      try await ctx.waitUntilSteady("divider heading", timeout: 3) { findDividerHeader(extDiv) }
      let divHeader = try ctx.unwrap(findDividerHeader(extDiv), "divider heading in drawer")
      let divOut = await E2EDragGesture.begin(at: NSPoint(x: divHeader.minX + 30, y: divHeader.midY), in: w)
      await divOut.move(to: NSPoint(x: divHeader.minX + 30, y: divHeader.midY + 12), duration: 0.1)
      await divOut.move(to: NSPoint(x: divHeader.minX + 30, y: height + 24), duration: 0.25)
      try await ctx.waitUntil("F12: populated divider shows shared exterior mini-window preview", timeout: 3) {
        app.sidebar.tabDrag?.draggedDivider === extDiv && app.sidebar.tabDrag?.isOutsideWindow == true
          && app.dragController.panel?.isVisible == true && app.dragController.panel?.showsMiniWindowPreview == true
      }
      await divOut.release()
      try await ctx.waitUntil("F12: divider exterior release finishes cleanly", timeout: 3) {
        !app.sidebar.isDragging && app.dragController.strip?.row.drag.showsDropAreas != true
      }
      try await self.sidebarAtRest(ctx, in: w)
      ctx.expect(fPage.dividerID == extDiv.id && fPage.folderID == folder.id && fPage.liveState.miniWindowID == nil,
                 "D73/F12: divider stays in folder with zero mini-windows after exterior release")
      app.sidebar.stripDropDown = nil
      app.actions.removeDivider(extDiv)
      try await ctx.waitUntil("drawer closed after F12", timeout: 3) { frame("strip.drawer") == nil }

      if let fav = app.actions.addFavorite(url: try ctx.fixture("/nav/a.html"), title: "Fav Out", open: false) {
        extraFav = fav
        try await ctx.waitUntil("fav tile shown for exterior", timeout: 3) { frame("strip.favorite.\(fav.id.uuidString)") != nil }
        try await self.sidebarAtRest(ctx, in: w)
        let favFrame = try ctx.unwrap(frame("strip.favorite.\(fav.id.uuidString)"), "fav tile for exterior")
        let favOut = await E2EDragGesture.begin(at: NSPoint(x: favFrame.midX, y: favFrame.midY), in: w)
        await favOut.move(to: NSPoint(x: favFrame.midX, y: height + 24), duration: 0.25)
        await favOut.release()
        try await ctx.waitUntil("D73: favorite exterior drag ended", timeout: 3) { !app.sidebar.isDragging && app.dragController.strip?.row.drag.showsDropAreas != true }
        ctx.expect(fav.isFavorite && fav.liveState.miniWindowID == nil, "D73: favorite exterior release opens no mini-window")
      }

      // Bottom strip: straight DOWN out bottom edge tears out (D72).
      app.sidebarPlacement = .bottom
      try await ctx.waitUntil("strip at bottom", timeout: 3) { stripFrame().map { abs($0.minY) < 1 } ?? false }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("d pill at bottom strip", timeout: 3) { pill(d.id) }
      let dBottomPill = try ctx.unwrap(pill(d.id), "d pill at bottom strip")
      let bottomOut = await E2EDragGesture.begin(at: NSPoint(x: dBottomPill.midX, y: dBottomPill.midY), in: w)
      await bottomOut.move(to: NSPoint(x: dBottomPill.midX, y: -24), duration: 0.25)
      try await ctx.waitUntil("D72: dragging straight out bottom edge marks outside window", timeout: 3) {
        app.sidebar.tabDrag?.isOutsideWindow == true
      }
      await bottomOut.release()
      try await ctx.waitUntil("D72: bottom-edge tear-out opens mini-window", timeout: 5) { d.liveState.miniWindowID != nil }
      app.effects.returnFromMiniWindow(d)
      try await ctx.waitUntil("d returned from bottom mini-window", timeout: 4) { d.liveState.miniWindowID == nil }
      app.sidebarPlacement = .top
      try await ctx.waitUntil("strip back at top", timeout: 3) { stripFrame().map { abs($0.maxY - height) < 1 } ?? false }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("a pill back at top", timeout: 3) { pill(a.id) }

      // 5. D77 & D78: native URL drops on visible strip list create pages in order leaving last shown, reject outside list
      // and unregistered types, and Agents offers .copy cursor yet refuses at perform time.
      let stripView = try ctx.unwrap(app.dragController.strip, "SidebarStrip")
      let url1 = try ctx.fixture("/nav/a.html")
      let url2 = try ctx.fixture("/nav/b.html")
      let urlPasteboard = NSPasteboard(name: NSPasteboard.Name("dew.e2e.strip.url.\(UUID().uuidString)"))
      urlPasteboard.clearContents()
      urlPasteboard.writeObjects([url1 as NSURL, url2 as NSURL])
      let textPasteboard = NSPasteboard(name: NSPasteboard.Name("dew.e2e.strip.text.\(UUID().uuidString)"))
      textPasteboard.clearContents()
      textPasteboard.setString("plain text only", forType: .string)
      let pillsPoint = try ctx.unwrap(pill(a.id), "a pill for URL drop")
      let chipFrame = try ctx.unwrap(frame("strip.workspace"), "workspace chip")

      let onList = StripTestDraggingInfo(window: w, location: NSPoint(x: pillsPoint.midX, y: pillsPoint.midY), pasteboard: urlPasteboard)
      ctx.expectEqual(stripView.draggingEntered(onList), .copy, "D77: URL drag over pills offers copy")
      let countBefore = ws.tabs.count
      ctx.expect(stripView.performDragOperation(onList), "D77: URL drop performs on strip pills")
      ctx.expectEqual(ws.tabs.count, countBefore + 2, "D77: two URLs created two tabs")
      ctx.expectEqual(ws.primaryTab?.url, url2, "D77: last dropped URL is shown")

      let offList = StripTestDraggingInfo(window: w, location: NSPoint(x: chipFrame.midX, y: chipFrame.midY), pasteboard: urlPasteboard)
      ctx.expectEqual(stripView.draggingEntered(offList), [], "D78: URL drag over workspace chip is rejected")
      ctx.expect(!stripView.performDragOperation(offList), "D78: URL drop over workspace chip imports nothing")

      let wrongType = StripTestDraggingInfo(window: w, location: NSPoint(x: pillsPoint.midX, y: pillsPoint.midY), pasteboard: textPasteboard)
      ctx.expectEqual(stripView.draggingEntered(wrongType), [], "D78: unregistered pasteboard type is rejected")

      if let agents = app.library.workspaces.first(where: \.isAgents) {
        app.actions.goToWorkspace(agents)
        try await ctx.waitUntil("on Agents workspace", timeout: 3) { app.currentWorkspace === agents }
        try await self.sidebarAtRest(ctx, in: w)
        let agentsBefore = agents.tabs.count
        let onAgents = StripTestDraggingInfo(window: w, location: NSPoint(x: pillsPoint.midX, y: pillsPoint.midY), pasteboard: urlPasteboard)
        ctx.expectEqual(stripView.draggingEntered(onAgents), .copy, "D77: Agents still offers copy cursor on hover")
        ctx.expect(!stripView.performDragOperation(onAgents), "D77: Agents refuses URL drop at perform time")
        ctx.expectEqual(agents.tabs.count, agentsBefore, "D77: Agents created no tabs")
        app.actions.goToWorkspace(ws)
      }
    }

    // Side split retention after local/title Side drops vs close-on-cancel, release-only boundary crossings in both
    // directions, secondary-window release cancellation and resign-active cleanup, preserved pickup age and frozen
    // carried session across owners, pane-card handoff inside the drawer's 40 pt side margin, and clipped-drawer /
    // All Pages native URL reception.
    // In front: the main window's title takes no first click, so in a window that isn't key a press on it only makes the
    // window key and carries nothing (as the page address specs, which drag the title too).
    s.test("sidebar at the top: Round 2 handoff — Side split retention, mouse-up transfers, second-window drop and cancel, frozen session/age, and drawer/All Pages margins",
           timeout: 180, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let t = try await self.topStrip(ctx, tree: [("a", []), ("b", []), ("c", []), ("d", []), ("e", []), ("f", [])], folder: ["f"])
      let (app, w, ws, folder) = (t.app, t.w, t.workspace, t.folder)
      await ctx.classicSidebarSwitchShown()
      let wasRow = app.preferences.enableWorkspaceRow
      let content = try ctx.unwrap(w.contentView, "content view")
      let height = content.bounds.height
      let stripView = try ctx.unwrap(app.dragController.strip, "SidebarStrip")
      let stripDrag = stripView.row.drag
      let (a, b, c, d, e) = (try t.page("a"), try t.page("b"), try t.page("c"), try t.page("d"), try t.page("e"))
      let otherWS = app.actions.createWorkspace(title: "R2 Target", icon: "star", goTo: false)
      var secondWindowApp: AppState?
      var extraTabs: [BrowserTab] = []
      ctx.onCleanup {
        if let secondWindowApp, !secondWindowApp.isClosed { secondWindowApp.window?.close() }
        for tab in extraTabs where tab.workspace != nil { app.actions.removeTab(tab, canUndo: false) }
        for tab in [a, b, c, d, e] {
          if tab.liveState.miniWindowID != nil { app.effects.returnFromMiniWindow(tab) }
          if tab.attachedToID != nil { app.actions.detach(tab) }
          if tab.displayInSideView { app.actions.toggleTabInSideView(tab) }
          if tab.pinned { app.actions.togglePin(tab, notify: false) }
        }
        if folder.isPinned { app.actions.setPinned(false, for: folder) }
        ws.liveState.selection = []
        app.sidebar.stripDropDown = nil
        app.rightPanel.showHover = false
        app.rightPanel.showing = false
        app.actions.deleteWorkspace(otherWS, undoable: false)
        app.preferences.enableWorkspaceRow = wasRow
        app.workspaceRowSettingChanged()
      }
      @MainActor func setRowMode(_ on: Bool) async throws {
        app.preferences.enableWorkspaceRow = on
        app.workspaceRowSettingChanged()
        try await self.sidebarAtRest(ctx, in: w)
        try await ctx.waitUntilSteady("a pill", timeout: 3) { pill(a.id) }
      }
      @MainActor func pill(_ id: UUID) -> NSRect? { E2EViewFrames.frame("strip.pill.\(id.uuidString)", in: w) }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func fromTopLeft(_ r: CGRect) -> NSPoint { NSPoint(x: r.midX, y: height - r.midY) }
      @MainActor func post(_ type: NSEvent.EventType, at p: NSPoint, in targetWindow: NSWindow = w) {
        if let ev = E2EInput.mouseEvent(type, at: p, in: targetWindow, pressure: type == .leftMouseUp ? 0 : 1) {
          E2EInput.dispatch(ev)
        }
      }

      try await setRowMode(true)
      app.actions.goToTab(a)
      app.rightPanel.showHover = false
      app.rightPanel.showing = false
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("b pill", timeout: 3) { pill(b.id) }

      // 1. With split closed, local Main -> empty Side cell moves b to Side and keeps
      // the split screen open showing b; Undo returns b to Main with right panel closed (2026-12-07).
      let bPill0 = try ctx.unwrap(pill(b.id), "b pill for empty Side")
      let toEmptySide = await E2EDragGesture.begin(at: NSPoint(x: bPill0.midX, y: bPill0.midY), in: w)
      await toEmptySide.move(to: NSPoint(x: bPill0.midX + 14, y: bPill0.midY), duration: 0.1)
      try await ctx.waitUntil("H2: empty Side cell shows", timeout: 3) { frame("strip.side.cell") != nil }
      try await ctx.waitUntilSteady("side cell", timeout: 3) { frame("strip.side.cell") }
      let sideCell0 = try ctx.unwrap(frame("strip.side.cell"), "side cell")
      await toEmptySide.move(to: NSPoint(x: sideCell0.midX, y: sideCell0.midY), duration: 0.25)
      try await ctx.waitUntil("H2: empty Side cell lights", timeout: 3) { stripDrag.overSideCell }
      await toEmptySide.release()
      try await ctx.waitUntil("Decision 1: b moved to Side keeping split open showing b", timeout: 3) {
        b.displayInSideView && ws.secondaryTab === b
          && app.rightPanel.showing && !app.rightPanel.showHover && app.rightPanel.sideViewType == .sideWebView
      }
      try await self.sidebarAtRest(ctx, in: w)
      app.undo()
      try await ctx.waitUntil("Decision 1: Undo after empty-Side drop returns b to Main with right panel closed", timeout: 3) {
        !b.displayInSideView && ws.secondaryTab == nil && !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening
      }
      try await self.sidebarAtRest(ctx, in: w)

      // 2.
      // 2a. Shown Main page c -> populated Side (b) with panel closed moves c to Side and keeps split open showing c;
      // Undo returns c to Main with b restored and right panel closed (2026-12-07).
      app.actions.sendPagesAcross([b], toSide: true)
      app.actions.goToTab(c)
      app.rightPanel.showHover = false
      app.rightPanel.showing = false
      try await ctx.waitUntil("2a: panel closed before shown Main -> populated Side", timeout: 3) {
        !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("c pill", timeout: 3) { pill(c.id) }
      let cPill0 = try ctx.unwrap(pill(c.id), "c pill for populated Side")
      let toPopSide = await E2EDragGesture.begin(at: NSPoint(x: cPill0.midX, y: cPill0.midY), in: w)
      await toPopSide.move(to: NSPoint(x: cPill0.midX + 14, y: cPill0.midY), duration: 0.1)
      try await ctx.waitUntil("2a: c lifted", timeout: 3) { stripDrag.isDragging }
      try await ctx.waitUntilSteady("b Side pill", timeout: 3) { pill(b.id) }
      let bSidePillNow = try ctx.unwrap(pill(b.id), "b Side pill")
      await toPopSide.move(to: NSPoint(x: bSidePillNow.maxX - 4, y: bSidePillNow.midY), duration: 0.25)
      _ = await ctx.poll(timeout: 0.25) { stripDrag.slotAfter == b.id || stripDrag.slotBefore == b.id }
      await toPopSide.release()
      try await ctx.waitUntil("Decision 1/D27: shown Main c moved to populated Side keeping split open showing c", timeout: 3) {
        c.displayInSideView && ws.secondaryTab === c
          && app.rightPanel.showing && !app.rightPanel.showHover && app.rightPanel.sideViewType == .sideWebView
      }
      try await self.sidebarAtRest(ctx, in: w)
      app.undo()
      try await ctx.waitUntil("Decision 1/D27: Undo returns c to Main with b restored and right panel closed", timeout: 3) {
        !c.displayInSideView && ws.secondaryTab === b && !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening
      }
      // 2b. Background Main d -> populated Side (b) with Downloads open moves d to Side and
      // shows d in .sideWebView; Undo restores Downloads and b (2026-12-07).
      app.actions.goToTab(a)
      app.rightPanel.sideViewType = .downloadManager
      app.rightPanel.showing = true
      try await ctx.waitUntil("2b: Downloads panel open", timeout: 3) {
        app.rightPanel.showing && app.rightPanel.sideViewType == .downloadManager
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("d pill", timeout: 3) { pill(d.id) }
      let dPillBg = try ctx.unwrap(pill(d.id), "background d pill")
      let bgToSide = await E2EDragGesture.begin(at: NSPoint(x: dPillBg.midX, y: dPillBg.midY), in: w)
      await bgToSide.move(to: NSPoint(x: dPillBg.midX + 14, y: dPillBg.midY), duration: 0.1)
      try await ctx.waitUntil("2b: d lifted", timeout: 3) { stripDrag.isDragging }
      let bSideBg = try ctx.unwrap(pill(b.id), "b Side pill for background move")
      await bgToSide.move(to: NSPoint(x: bSideBg.maxX - 4, y: bSideBg.midY), duration: 0.25)
      _ = await ctx.poll(timeout: 0.25) { stripDrag.slotAfter == b.id || stripDrag.slotBefore == b.id }
      await bgToSide.release()
      try await ctx.waitUntil("Decision 1/D27: background d moved to Side showing d in .sideWebView", timeout: 3) {
        d.displayInSideView && ws.secondaryTab === d && app.rightPanel.showing && app.rightPanel.sideViewType == .sideWebView
      }
      try await self.sidebarAtRest(ctx, in: w)
      app.undo()
      try await ctx.waitUntil("Decision 1/D27: Undo restores Downloads and b", timeout: 3) {
        !d.displayInSideView && ws.secondaryTab === b
          && app.rightPanel.showing && app.rightPanel.sideViewType == .downloadManager
      }
      // Place d back in Side after b for Step 2c's Side-to-Side reorder checks.
      app.actions.sendPagesAcross([d], toSide: true)
      try await ctx.waitUntil("2b->2c: d placed in Side", timeout: 3) { d.displayInSideView && b.displayInSideView }
      // 2c. Loose Side-to-Side reorder keeps a closed panel closed while matching column's stored
      // .sideWebView view type, and switches an open Downloads panel to .sideWebView on completion (1:1 with column).
      app.rightPanel.sideViewType = .downloadManager
      app.rightPanel.showing = false
      try await ctx.waitUntil("2c: panel closed with hidden Downloads before Side reorder", timeout: 3) {
        !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening && app.rightPanel.sideViewType == .downloadManager
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("d Side pill", timeout: 3) { pill(d.id) }
      let dSide0 = try ctx.unwrap(pill(d.id), "d Side pill for reorder")
      let sideReorderClosed = await E2EDragGesture.begin(at: NSPoint(x: dSide0.midX, y: dSide0.midY), in: w)
      await sideReorderClosed.move(to: NSPoint(x: dSide0.midX - 14, y: dSide0.midY), duration: 0.1)
      try await ctx.waitUntil("2c: d lifted", timeout: 3) { stripDrag.isDragging }
      try await ctx.waitUntilSteady("b Side pill", timeout: 3) { pill(b.id) }
      let bSideBefore = try ctx.unwrap(pill(b.id), "b Side pill before")
      await sideReorderClosed.move(to: NSPoint(x: bSideBefore.minX + 4, y: bSideBefore.midY), duration: 0.25)
      _ = await ctx.poll(timeout: 0.25) { stripDrag.slotBefore == b.id || stripDrag.slotAfter == b.id }
      await sideReorderClosed.release()
      try await ctx.waitUntil("F4: d reordered before b in Side", timeout: 3) {
        let sideIDs = ws.secondaryTabs.map(\.id)
        guard let di = sideIDs.firstIndex(of: d.id), let bi = sideIDs.firstIndex(of: b.id) else { return false }
        return di < bi && !stripDrag.showsDropAreas
      }
      try await self.sidebarAtRest(ctx, in: w)
      ctx.expect(!app.rightPanel.showing && !app.rightPanel.isShowingOrOpening && app.rightPanel.sideViewType == .sideWebView,
                 "F4: closed-panel loose Side reorder keeps panel closed and matches column stored .sideWebView",
                 "showing=\(app.rightPanel.showing) view=\(app.rightPanel.sideViewType)")
      app.rightPanel.sideViewType = .downloadManager
      app.rightPanel.showing = true
      try await ctx.waitUntil("2c: Downloads panel open for Side reorder", timeout: 3) {
        app.rightPanel.showing && app.rightPanel.sideViewType == .downloadManager
      }
      let bSide1 = try ctx.unwrap(pill(b.id), "b Side pill for auxiliary reorder")
      let sideReorderAux = await E2EDragGesture.begin(at: NSPoint(x: bSide1.midX, y: bSide1.midY), in: w)
      await sideReorderAux.move(to: NSPoint(x: bSide1.midX - 14, y: bSide1.midY), duration: 0.1)
      try await ctx.waitUntil("2c aux: b lifted", timeout: 3) { stripDrag.isDragging }
      try await ctx.waitUntilSteady("d Side pill", timeout: 3) { pill(d.id) }
      let dSideBefore = try ctx.unwrap(pill(d.id), "d Side pill before")
      await sideReorderAux.move(to: NSPoint(x: dSideBefore.minX + 4, y: dSideBefore.midY), duration: 0.25)
      _ = await ctx.poll(timeout: 0.25) { stripDrag.slotBefore == d.id || stripDrag.slotAfter == d.id }
      await sideReorderAux.release()
      try await ctx.waitUntil("F4: direct loose Side reorder matches column .sideWebView on completion", timeout: 3) {
        let sideIDs = ws.secondaryTabs.map(\.id)
        guard let di = sideIDs.firstIndex(of: d.id), let bi = sideIDs.firstIndex(of: b.id) else { return false }
        return bi < di && app.rightPanel.showing && app.rightPanel.sideViewType == .sideWebView
      }
      try await self.sidebarAtRest(ctx, in: w)
      // 2d. Loose Side page dragged into neutral content (handed off), returned to strip
      // (reclaimed) preserves Downloads while still dragging, then selects .sideWebView once on completion (1:1 column).
      app.rightPanel.sideViewType = .downloadManager
      app.rightPanel.showing = true
      try await ctx.waitUntil("2d: Downloads open before detour", timeout: 3) {
        app.rightPanel.showing && app.rightPanel.sideViewType == .downloadManager
      }
      let stripForDetour = try ctx.unwrap(E2EViewFrames.frame("sidebar", in: w, pastLeftEdge: true), "top strip for F4 detour")
      let dSideDetour = try ctx.unwrap(pill(d.id), "d Side pill for handoff detour")
      let detourReorder = await E2EDragGesture.begin(at: NSPoint(x: dSideDetour.midX, y: dSideDetour.midY), in: w)
      await detourReorder.move(to: NSPoint(x: dSideDetour.midX, y: stripForDetour.minY - 120), duration: 0.2)
      try await ctx.waitUntil("F4: loose Side page d handed off into neutral content", timeout: 3) {
        stripDrag.handedOff && app.sidebar.isDragging
      }
      ctx.expect(app.rightPanel.showing && app.rightPanel.sideViewType == .downloadManager,
                 "F4: Downloads stays open while loose Side page is handed off")
      let bSideTarget = try ctx.unwrap(pill(b.id), "b Side pill for reclaim reorder")
      await detourReorder.move(to: NSPoint(x: bSideTarget.minX + 4, y: bSideTarget.midY), duration: 0.25)
      try await ctx.waitUntil("F4: d reclaimed onto strip without replacing Downloads mid-drag", timeout: 3) {
        !stripDrag.handedOff && stripDrag.isDragging
      }
      ctx.expect(app.rightPanel.showing && app.rightPanel.sideViewType == .downloadManager,
                 "F4: reclaiming loose Side page keeps Downloads intact while drag is still live",
                 "showing=\(app.rightPanel.showing) view=\(app.rightPanel.sideViewType)")
      _ = await ctx.poll(timeout: 0.25) { stripDrag.slotBefore == b.id || stripDrag.slotAfter == b.id }
      await detourReorder.release()
      try await ctx.waitUntil("F4: d reordered before b after content detour selects .sideWebView on completion", timeout: 3) {
        let sideIDs = ws.secondaryTabs.map(\.id)
        guard let di = sideIDs.firstIndex(of: d.id), let bi = sideIDs.firstIndex(of: b.id) else { return false }
        return di < bi && !stripDrag.showsDropAreas && !app.sidebar.isDragging
          && app.rightPanel.showing && app.rightPanel.sideViewType == .sideWebView
      }
      try await self.sidebarAtRest(ctx, in: w)
      // 2e. Control: loose Side page dragged into neutral content with Downloads open and released there
      // (cancel) leaves Side order unchanged and applies column's finish rule (.sideWebView).
      app.rightPanel.sideViewType = .downloadManager
      app.rightPanel.showing = true
      try await ctx.waitUntil("2e: Downloads open before neutral cancel", timeout: 3) {
        app.rightPanel.showing && app.rightPanel.sideViewType == .downloadManager
      }
      let bSideCancel = try ctx.unwrap(pill(b.id), "b Side pill for handoff cancel")
      let detourCancel = await E2EDragGesture.begin(at: NSPoint(x: bSideCancel.midX, y: bSideCancel.midY), in: w)
      await detourCancel.move(to: NSPoint(x: bSideCancel.midX, y: stripForDetour.minY - 120), duration: 0.2)
      try await ctx.waitUntil("F4 control: loose Side page b handed off into neutral content", timeout: 3) {
        stripDrag.handedOff && app.sidebar.isDragging
      }
      await detourCancel.release()
      try await ctx.waitUntil("F4 control: neutral release ends drag", timeout: 3) {
        !app.sidebar.isDragging && !stripDrag.showsDropAreas
      }
      try await self.sidebarAtRest(ctx, in: w)
      let sideIDsAfterCancel = ws.secondaryTabs.map(\.id)
      ctx.expect(sideIDsAfterCancel.firstIndex(of: d.id) ?? 99 < sideIDsAfterCancel.firstIndex(of: b.id) ?? -1,
                 "F4 control: canceled release leaves Side order unchanged")
      ctx.expect(app.rightPanel.showing && app.rightPanel.sideViewType == .sideWebView,
                 "F4 control: canceled loose Side handoff matches column .sideWebView on completion",
                 "showing=\(app.rightPanel.showing) view=\(app.rightPanel.sideViewType)")
      app.actions.sendPagesAcross([b, d], toSide: false)
      app.rightPanel.showHover = false
      app.rightPanel.showing = false
      app.actions.goToTab(a)
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("d pill", timeout: 3) { pill(d.id) }

      // 3. H2 control: canceling a Main drag still closes the provisional hover split.
      let dPillCancel = try ctx.unwrap(pill(d.id), "d pill for hover cancel")
      let sTop = try ctx.unwrap(E2EViewFrames.frame("sidebar", in: w, pastLeftEdge: true), "top strip")
      let cancelHover = await E2EDragGesture.begin(at: NSPoint(x: dPillCancel.midX, y: dPillCancel.midY), in: w)
      await cancelHover.move(to: NSPoint(x: dPillCancel.midX + 14, y: dPillCancel.midY), duration: 0.1)
      try await ctx.waitUntil("H2 control: provisional hover split opened", timeout: 3) {
        app.rightPanel.showing && app.rightPanel.showHover
      }
      // Release back on home / cancel: split closes.
      await cancelHover.move(to: NSPoint(x: dPillCancel.midX, y: dPillCancel.midY), duration: 0.1)
      await cancelHover.release()
      try await ctx.waitUntil("H2 control: canceled drag closes provisional hover split", timeout: 3) {
        !app.rightPanel.showing && !app.rightPanel.showHover
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("a title", timeout: 3) { frame("topbar.title.\(a.id.uuidString)") }

      // 4. Lift title, age > 250 ms over
      // content, send a single Side-entry drag event and read `overSideCell` inside `onDragEventProcessed` for that
      // exact posted event (timestamp + tracked point + active session) before any timer or mouse-up can retrack.
      let titleFrame = try ctx.unwrap(frame("topbar.title.\(a.id.uuidString)"), "a title for aged Side drop")
      let titleStart = NSPoint(x: titleFrame.midX, y: titleFrame.midY)
      post(.leftMouseDown, at: titleStart)
      await ctx.sleep(0.08)
      post(.leftMouseDragged, at: NSPoint(x: titleStart.x + 12, y: titleStart.y))
      try await ctx.waitUntil("M5: title drag started with Side cell shown", timeout: 3) {
        app.sidebar.addressDragTabID == a.id && app.sidebar.tabDrag != nil && frame("strip.side.cell") != nil
      }
      let expectedSession = try ctx.unwrap(app.sidebar.tabDrag, "M5 active title session")
      await ctx.sleep(0.35)
      let sideCellTitle = try ctx.unwrap(frame("strip.side.cell"), "side cell for aged title")
      let sideMid = NSPoint(x: sideCellTitle.midX, y: sideCellTitle.midY)
      let expectedTopLeft = CGPoint(x: sideMid.x, y: content.bounds.height - sideMid.y)
      let entryEvent = try ctx.unwrap(E2EInput.mouseEvent(.leftMouseDragged, at: sideMid, in: w), "M5 entry drag event")
      let entryTimestamp = entryEvent.timestamp
      var litOnEntry: Bool?
      app.dragController.onDragEventProcessed = { timestamp, point, session in
        guard abs(timestamp - entryTimestamp) < 0.000_001,
              abs(point.x - expectedTopLeft.x) < 0.5,
              abs(point.y - expectedTopLeft.y) < 0.5,
              session === expectedSession else { return }
        litOnEntry = stripDrag.overSideCell
      }
      defer { app.dragController.onDragEventProcessed = nil }
      E2EInput.dispatch(entryEvent)
      try await ctx.waitUntil("M5: entry event processed for active title session", timeout: 3) { litOnEntry != nil }
      ctx.expect(litOnEntry == true, "M5: aged title arms empty Side immediately on entry")
      post(.leftMouseUp, at: sideMid)
      try await ctx.waitUntil("M5/Decision 1: aged title commits to Side keeping split open showing a", timeout: 3) {
        a.displayInSideView && ws.secondaryTab === a
          && app.rightPanel.showing && !app.rightPanel.showHover && app.rightPanel.sideViewType == .sideWebView
      }
      try await self.sidebarAtRest(ctx, in: w)
      app.undo()
      try await ctx.waitUntil("M5/Decision 1: Undo returns a to Main with right panel closed", timeout: 3) {
        !a.displayInSideView && ws.secondaryTab == nil && !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening
      }
      app.actions.goToTab(a)
      try await self.sidebarAtRest(ctx, in: w)

      // 5. H4 (shared -> local on mouse-up only): all Main items pinned + Side fixture; drag a into page content
      // (handed off), then post a single .leftMouseUp directly onto strip.main.cell with NO prior drag move back onto
      // the strip.
      app.actions.togglePin(a, notify: false)
      app.actions.togglePin(b, notify: false)
      app.actions.setPinned(true, for: folder)
      app.actions.sendPagesAcross([c, d, e], toSide: true)
      app.actions.goToTab(a)
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("d pill", timeout: 3) { pill(d.id) }
      let aPinnedPill = try ctx.unwrap(pill(a.id), "a pinned pill")
      let aStart = NSPoint(x: aPinnedPill.midX, y: aPinnedPill.midY)
      post(.leftMouseDown, at: aStart)
      await ctx.sleep(0.12)
      post(.leftMouseDragged, at: NSPoint(x: aStart.x + 14, y: aStart.y))
      try await ctx.waitUntil("H4: Main cell shown for pinned lift", timeout: 3) { frame("strip.main.cell") != nil }
      try await ctx.waitUntilSteady("strip.main.cell", timeout: 3) { frame("strip.main.cell") }
      let mainCellH4 = try ctx.unwrap(frame("strip.main.cell"), "strip.main.cell")
      let contentMid = NSPoint(x: content.bounds.width * 0.35, y: sTop.minY - 120)
      post(.leftMouseDragged, at: contentMid)
      try await ctx.waitUntil("H4: drag handed off to shared controller", timeout: 3) {
        stripDrag.handedOff && app.sidebar.isDragging
      }
      // Single mouse-up jump directly onto Main cell (no intermediate mouseDragged back onto strip).
      post(.leftMouseUp, at: NSPoint(x: mainCellH4.midX, y: mainCellH4.midY))
      try await ctx.waitUntil("H4: release-only return onto Main cell reclaims and unpins a once", timeout: 3) {
        !a.pinned && !a.displayInSideView && !app.sidebar.isDragging && !stripDrag.showsDropAreas
      }
      app.actions.togglePin(b, notify: false)
      app.actions.setPinned(false, for: folder)
      app.actions.sendPagesAcross([c, d, e], toSide: false)
      app.rightPanel.showing = false
      try await self.sidebarAtRest(ctx, in: w)

      // 6. H4 (local -> shared on mouse-up only) + M5 (frozen carriedSession across handoff):
      // Select [b, c], lift b locally, mutate live selection to [b], then post .leftMouseUp directly on otherWS's rail tile.
      try await setRowMode(false)
      try await ctx.waitUntil("H4/M5: docked rail shows otherWS tile", timeout: 3) {
        frame("sidebar.rail") != nil && app.sidebar.dropFrames.visibleWorkspaceFrame(otherWS.id) != nil
      }
      let otherRailTile = try ctx.unwrap(app.sidebar.dropFrames.visibleWorkspaceFrame(otherWS.id), "otherWS rail tile")
      ws.liveState.selection = [b, c]
      let bRailPill = try ctx.unwrap(pill(b.id), "b pill in rail mode")
      let bStart = NSPoint(x: bRailPill.midX, y: bRailPill.midY)
      post(.leftMouseDown, at: bStart)
      await ctx.sleep(0.12)
      post(.leftMouseDragged, at: NSPoint(x: bStart.x + 14, y: bStart.y))
      try await ctx.waitUntil("H4/M5: local strip drag active", timeout: 3) { stripDrag.isDragging && !stripDrag.handedOff }
      // Mutate live selection AFTER local lift, BEFORE mouse-up handoff.
      ws.liveState.selection = [b]
      // Single mouse-up jump directly onto otherWS's docked rail tile.
      post(.leftMouseUp, at: fromTopLeft(otherRailTile))
      try await ctx.waitUntil("H4+M5: release-only handoff moves frozen [b, c] payload to otherWS", timeout: 4) {
        b.workspace === otherWS && c.workspace === otherWS && !app.sidebar.isDragging && !stripDrag.showsDropAreas
      }
      app.actions.moveTab(b, to: ws, canUndo: false)
      app.actions.moveTab(c, to: ws, canUndo: false)
      ws.liveState.selection = []
      try await setRowMode(true)

      // 7. M1 + T13: releasing a handed-off strip drag in a second browser window moves the page into the workspace it
      // shows, as from the sidebar, with no mini-window; in another Dew window that isn't one (a mini-window), it cancels
      // cleanly. App deactivation mid-handoff cleans up both controllers.
      let second = app.services.windows.openWindow(showing: otherWS,
                                                   frame: NSRect(x: w.frame.maxX + 40, y: w.frame.minY, width: 600, height: 500),
                                                   makeKey: false)
      secondWindowApp = second
      let w2 = try ctx.unwrap(second.window, "second Dew window")
      w.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("M1: main window key", timeout: 3) { w.isKeyWindow }
      try await ctx.waitUntilSteady("d pill", timeout: 3) { pill(d.id) }
      let dPillM1 = try ctx.unwrap(pill(d.id), "d pill for M1")
      let dStart = NSPoint(x: dPillM1.midX, y: dPillM1.midY)
      post(.leftMouseDown, at: dStart)
      await ctx.sleep(0.12)
      post(.leftMouseDragged, at: NSPoint(x: dStart.x, y: sTop.minY - 120))
      try await ctx.waitUntil("M1: d handed off to shared controller", timeout: 3) {
        stripDrag.handedOff && app.sidebar.isDragging
      }
      // Release inside the second Dew window (outside w's frame): into the workspace it shows, not a tear-out.
      post(.leftMouseUp, at: NSPoint(x: 120, y: 120), in: w2)
      try await ctx.waitUntil("M1: second-window release moves d into the workspace it shows", timeout: 3) {
        !app.sidebar.isDragging && !stripDrag.showsDropAreas && d.workspace === otherWS
      }
      try await self.sidebarAtRest(ctx, in: w)
      ctx.expect(d.liveState.miniWindowID == nil, "M1: releasing in another Dew window opens no mini-window")
      app.actions.moveTab(d, to: ws, canUndo: false)
      w2.close()
      secondWindowApp = nil
      try await ctx.waitUntil("M1: second window closed", timeout: 3) { !w2.isVisible }
      w.makeKeyAndOrderFront(nil)

      // Released in a Dew mini-window (not a browser window), without ⌥: cancels cleanly, nothing moves.
      let (drv, _) = try await ctx.shell()
      app.effects.openMiniWindows(for: [c])
      try await ctx.waitUntil("M1: c in a mini-window", timeout: 4) { drv.e2eMiniWindow(tabID: c.id.uuidString) != nil }
      let miniC = try ctx.unwrap(drv.e2eMiniWindow(tabID: c.id.uuidString), "c's mini-window")
      ctx.env.registerOwnWindow(miniC)
      w.makeKeyAndOrderFront(nil)
      let dPillMini = try await ctx.waitUntilSteady("d pill for the mini-window release", timeout: 3) { pill(d.id) }
      let dMiniStart = NSPoint(x: dPillMini.midX, y: dPillMini.midY)
      post(.leftMouseDown, at: dMiniStart)
      await ctx.sleep(0.12)
      post(.leftMouseDragged, at: NSPoint(x: dMiniStart.x, y: sTop.minY - 120))
      try await ctx.waitUntil("M1: d handed off again", timeout: 3) { stripDrag.handedOff && app.sidebar.isDragging }
      post(.leftMouseUp, at: NSPoint(x: 40, y: 40), in: miniC)
      try await ctx.waitUntil("M1: a mini-window release cancels the drag cleanly", timeout: 3) {
        !app.sidebar.isDragging && !stripDrag.showsDropAreas
      }
      ctx.expect(d.workspace === ws && d.liveState.miniWindowID == nil, "M1: d stays, no mini-window")
      app.effects.returnFromMiniWindow(c)
      try await ctx.waitUntil("M1: c back from its mini-window", timeout: 4) { c.liveState.miniWindowID == nil }
      try await ctx.waitUntilSteady("e pill", timeout: 3) { pill(e.id) }

      // T13: app deactivation while handed off ends both shared and strip drags cleanly.
      let ePillResign = try ctx.unwrap(pill(e.id), "e pill for resign")
      let eStart = NSPoint(x: ePillResign.midX, y: ePillResign.midY)
      post(.leftMouseDown, at: eStart)
      await ctx.sleep(0.12)
      post(.leftMouseDragged, at: NSPoint(x: eStart.x, y: sTop.minY - 120))
      try await ctx.waitUntil("T13: e handed off before resign", timeout: 3) { stripDrag.handedOff && app.sidebar.isDragging }
      NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
      try await ctx.waitUntil("T13: resign active cleans up handed-off drag", timeout: 3) {
        !app.sidebar.isDragging && !stripDrag.showsDropAreas
      }
      NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
      post(.leftMouseUp, at: eStart)
      try await self.sidebarAtRest(ctx, in: w)

      // 8. M7 + D69/D71: with a folder drawer open, moving into the 40 pt margin immediately beside the drawer
      // over the visible pairCard hands off immediately and attaches.
      app.actions.goToTab(a)
      app.rightPanel.showHover = false
      app.rightPanel.showing = false
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("folder pill", timeout: 3) { pill(folder.id) }
      let fPillOpen = try ctx.unwrap(pill(folder.id), "folder pill to open drawer")
      await E2EInput.click(at: NSPoint(x: fPillOpen.midX, y: fPillOpen.midY), in: w)
      try await ctx.waitUntil("M7: folder drawer opened", timeout: 3) { frame("strip.drawer") != nil }
      let dPillM7 = try ctx.unwrap(pill(d.id), "d pill for drawer-margin pairCard")
      let marginDrag = await E2EDragGesture.begin(at: NSPoint(x: dPillM7.midX, y: dPillM7.midY), in: w)
      await marginDrag.move(to: NSPoint(x: dPillM7.midX + 14, y: dPillM7.midY), duration: 0.1)
      try await ctx.waitUntil("M7: pairCard visible while drawer open", timeout: 3) {
        app.sidebar.dropFrames.pairCard != nil
      }
      // Wait for strip drop cells (favorites/pin) to finish shifting the folder pill and drawer before reading live drawerWin.
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("strip.drawer", timeout: 3) { frame("strip.drawer") }
      let drawerWin = try ctx.unwrap(frame("strip.drawer"), "live open drawer frame after lift")
      let pairRectM7 = try ctx.unwrap(app.sidebar.dropFrames.pairCard, "pairCard M7")
      let sideRectM7 = app.sidebar.dropFrames.splitScreen
      // Pick a point inside the old 40 pt besideDrawer band (18 pt past drawer's live edge, level with drawer) inside pairCard.
      let rightCandidate = drawerWin.maxX + 18
      let leftCandidate = drawerWin.minX - 18
      let rightFits = rightCandidate >= pairRectM7.minX + 4 && rightCandidate <= (sideRectM7?.minX ?? pairRectM7.maxX) - 4
      let marginX = rightFits ? rightCandidate : max(pairRectM7.minX + 8, leftCandidate)
      let pairTopAppKit = height - pairRectM7.minY
      let pairBottomAppKit = height - pairRectM7.maxY
      let marginY = min(min(drawerWin.maxY - 6, pairTopAppKit - 8), max(drawerWin.minY + 6, pairBottomAppKit + 8))
      await marginDrag.move(to: NSPoint(x: marginX, y: marginY), duration: 0.25)
      let litPair: Bool
      do {
        try await ctx.waitUntil("M7: uncovered pairCard inside drawer 40 pt margin hands off and lights", timeout: 3) {
          app.sidebar.tabDrag?.hoveredTarget == .pairWithMain
        }
        litPair = true
      } catch {
        await marginDrag.release()
        throw error
      }
      ctx.expect(litPair, "M7: pairCard lit inside drawer margin")
      await marginDrag.release()
      try await ctx.waitUntil("M7: d attached to a from drawer margin", timeout: 3) { ws.attachedSide(of: a) === d }
      app.actions.detach(d)
      app.rightPanel.showing = false
      app.sidebar.stripDropDown = nil
      try await ctx.waitUntil("M7: drawer closed", timeout: 3) { frame("strip.drawer") == nil }
      try await self.sidebarAtRest(ctx, in: w)

      // 9. M7 + D77 + D78: visible All Pages panel and unclipped drawer accept native URL drops, while a drawer's
      // clipped-away portion and blank content outside reject them.
      let url1 = try ctx.fixture("/nav/a.html")
      let urlPB = NSPasteboard(name: NSPasteboard.Name("dew.e2e.strip.r2.\(UUID().uuidString)"))
      urlPB.clearContents()
      urlPB.writeObjects([url1 as NSURL])

      // 9a. Clipped drawer rejects native URL drops on its clipped-away left side and accepts on its visible portion.
      for _ in 0..<20 {
        if let extra = app.actions.createTab(in: ws, url: url1, switchToTab: false) { extraTabs.append(extra) }
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("folder pill", timeout: 3) { pill(folder.id) }
      let fPillClip = try ctx.unwrap(pill(folder.id), "folder pill for clipped drawer")
      await E2EInput.click(at: NSPoint(x: fPillClip.midX, y: fPillClip.midY), in: w)
      try await ctx.waitUntil("M7: drawer opened for clip test", timeout: 3) { frame("strip.drawer") != nil }
      let pillView = try ctx.unwrap(E2EViewFrames.taggedView("strip.pill.\(folder.id.uuidString)", in: w), "folder pill view")
      let scroll = try ctx.unwrap(pillView.enclosingScrollView, "folder pill scroll view")
      scroll.contentView.scroll(to: NSPoint(x: 90, y: 0))
      scroll.reflectScrolledClipView(scroll.contentView)
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("clipped drawer", timeout: 3) { frame("strip.drawer") }
      let fullDrawerWin = try ctx.unwrap(frame("strip.drawer"), "clipped drawer frame")
      let pillsWin = stripView.row.pills.convert(stripView.row.pills.bounds, to: nil)
      let clippedX = fullDrawerWin.minX + 6
      try ctx.require(clippedX < pillsWin.minX - 16,
                      "M7: folder drawer scrolled past pills left clip (\(clippedX) < \(pillsWin.minX - 16))")
      let onClipped = StripTestDraggingInfo(window: w, location: NSPoint(x: clippedX, y: fullDrawerWin.midY), pasteboard: urlPB)
      ctx.expectEqual(stripView.draggingEntered(onClipped), [], "M7/D78: clipped-away drawer edge rejects native URL drop")
      ctx.expect(!stripView.performDragOperation(onClipped), "M7/D78: clipped-away drawer imports nothing")
      let visibleX = max(fullDrawerWin.minX, pillsWin.minX) + 20
      let onVisibleDrawer = StripTestDraggingInfo(window: w, location: NSPoint(x: visibleX, y: fullDrawerWin.midY), pasteboard: urlPB)
      ctx.expectEqual(stripView.draggingEntered(onVisibleDrawer), .copy, "M7/D77: visible unclipped drawer accepts native URL drop")
      scroll.contentView.scroll(to: .zero)
      scroll.reflectScrolledClipView(scroll.contentView)
      app.sidebar.stripDropDown = nil
      for tab in extraTabs where tab.workspace != nil { app.actions.removeTab(tab, canUndo: false) }
      extraTabs.removeAll()
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("strip.allPages", timeout: 3) { frame("strip.allPages") }

      // 9b. Visible All Pages panel accepts native URL drops, and blank content outside rejects them.
      let allPagesBtn = try ctx.unwrap(frame("strip.allPages"), "All Pages button")
      let allPagesDropPoint = NSPoint(x: allPagesBtn.maxX - 40, y: sTop.minY - 60)
      app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
      try await ctx.waitUntil("D77: All Pages list visible", timeout: 3) {
        stripView.draggingEntered(StripTestDraggingInfo(window: w, location: allPagesDropPoint, pasteboard: urlPB)) == .copy
      }
      let onAllPages = StripTestDraggingInfo(window: w, location: allPagesDropPoint, pasteboard: urlPB)
      let beforeURLCount = ws.tabs.count
      ctx.expect(stripView.performDragOperation(onAllPages), "D77: All Pages list accepts native URL drop")
      ctx.expectEqual(ws.tabs.count, beforeURLCount + 1, "D77: URL dropped on All Pages created tab")
      let outsideAllPages = StripTestDraggingInfo(window: w, location: NSPoint(x: 40, y: content.bounds.height * 0.4), pasteboard: urlPB)
      ctx.expectEqual(stripView.draggingEntered(outsideAllPages), [], "D78: blank content outside All Pages rejects URL drop")
      app.sidebar.stripDropDown = nil
    }

    // Frozen multi-root selection keeps Attach to and empty Favorites
    // rejected after live selection shrinks; uncovered card 6 pt above a docked bottom strip wins over the 8 pt strip
    // return slop; workspace switch and layout switch mid-handoff finish both controllers with no mini-window tear-out.
    s.test("sidebar at the top and bottom: Round 3 — frozen selection eligibility, bottom 6 pt card edge, and mid-handoff workspace/layout cancel",
           timeout: 180, requires: [.shellDriver, .fixtures]) { ctx in
      let t = try await self.topStrip(ctx, tree: [("a", []), ("b", []), ("c", []), ("d", []), ("e", [])], folder: [])
      let (app, w, ws) = (t.app, t.w, t.workspace)
      let content = try ctx.unwrap(w.contentView, "content view")
      let height = content.bounds.height
      let (a, b, c, d, e) = (try t.page("a"), try t.page("b"), try t.page("c"), try t.page("d"), try t.page("e"))
      let otherWS = app.actions.createWorkspace(title: "R3 Switch", icon: "star", goTo: false)
      let savedFavorites = app.library.favorites(for: ws)
      let priorRow = app.preferences.enableWorkspaceRow
      ctx.onCleanup {
        for tab in [a, b, c, d, e] {
          if tab.liveState.miniWindowID != nil { app.effects.returnFromMiniWindow(tab) }
          if tab.attachedToID != nil { app.actions.detach(tab) }
          if tab.isFavorite { app.library.removeFavorite(tab) }
          if tab.displayInSideView { app.actions.toggleTabInSideView(tab) }
        }
        for fav in app.library.favorites(for: ws) { app.library.removeFavorite(fav) }
        for fav in savedFavorites { app.library.insertFavorite(fav, in: ws.favoriteScope) }
        ws.liveState.selection = []
        app.rightPanel.showHover = false
        app.rightPanel.showing = false
        app.actions.deleteWorkspace(otherWS, undoable: false)
        app.preferences.enableWorkspaceRow = priorRow
        app.workspaceRowSettingChanged()
      }
      @MainActor func pill(_ id: UUID) -> NSRect? { E2EViewFrames.frame("strip.pill.\(id.uuidString)", in: w) }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func post(_ type: NSEvent.EventType, at p: NSPoint) {
        if let ev = E2EInput.mouseEvent(type, at: p, in: w, pressure: type == .leftMouseUp ? 0 : 1) {
          E2EInput.dispatch(ev)
        }
      }

      app.preferences.enableWorkspaceRow = true
      app.workspaceRowSettingChanged()
      for fav in savedFavorites { app.library.removeFavorite(fav) }
      app.actions.goToTab(a)
      app.rightPanel.showHover = false
      app.rightPanel.showing = false
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("b pill", timeout: 3) { pill(b.id) }

      // 1. Bug 5 + M5 + D55 + D71: lift 2-root selection [b, c], then shrink live selection to [b] while strip owns
      // the drag. Neither Attach to nor the empty Favorites well may appear or accept b.
      let stripDrag = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
      ws.liveState.selection = [b, c]
      let bPill = try ctx.unwrap(pill(b.id), "b pill for frozen multi-root")
      let bStart = NSPoint(x: bPill.midX, y: bPill.midY)
      post(.leftMouseDown, at: bStart)
      await ctx.sleep(0.1)
      post(.leftMouseDragged, at: NSPoint(x: bStart.x + 14, y: bStart.y))
      try await ctx.waitUntil("Bug 5: local strip drag started with 2 carried roots", timeout: 3) {
        stripDrag.isDragging && stripDrag.carriedSession?.roots.count == 2
      }
      // Shrink live selection after pickup.
      ws.liveState.selection = [b]
      try await self.sidebarAtRest(ctx, in: w)
      ctx.expect(!DragController.pairTakes(b, app: app), "Bug 5/D71: Attach to stays ineligible for 2-root pickup after selection shrinks")
      ctx.expect(app.sidebar.dropFrames.pairCard == nil, "Bug 5/D71: pairCard stays hidden for 2-root pickup")
      ctx.expect(!StripDrag.canDropFavorite(b, in: ws, emptySet: true, app: app),
                 "Bug 5/D55: empty Favorites well stays ineligible for 2-root pickup")
      ctx.expect(frame("strip.favorites.cell") == nil, "Bug 5/D55: empty Favorites drop cell stays hidden")
      let chipFrame = try ctx.unwrap(frame("strip.workspace"), "workspace chip")
      post(.leftMouseDragged, at: NSPoint(x: chipFrame.maxX + 20, y: chipFrame.midY))
      await ctx.sleep(0.1)
      post(.leftMouseUp, at: NSPoint(x: chipFrame.maxX + 20, y: chipFrame.midY))
      try await ctx.waitUntil("Bug 5: drag ended", timeout: 3) { !stripDrag.showsDropAreas }
      ctx.expect(!b.isFavorite && !c.isFavorite, "Bug 5/D55: releasing over empty Favorites area converts neither root")
      ws.liveState.selection = []
      try await self.sidebarAtRest(ctx, in: w)

      // 2. M7 + D69 + D70 + T2: on docked bottom strip (4 pt card gap), an eligible open Side card at 2 pt inside its
      // bottom edge (6 pt above the strip, inside the old 8 pt slop band) must hand off and commit.
      app.sidebarPlacement = .bottom
      app.actions.sendPagesAcross([e], toSide: true)
      app.actions.goToTab(a)
      app.rightPanel.sideViewType = .sideWebView
      app.rightPanel.showing = true
      try await ctx.waitUntil("M7: bottom strip docked with split open", timeout: 3) {
        guard let f = frame("sidebar") else { return false }
        return abs(f.minY) < 1.5 && app.rightPanel.showing && app.rightPanel.sideViewType == .sideWebView
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("b pill bottom", timeout: 3) { pill(b.id) }
      let bottomStripDrag = try ctx.unwrap(app.dragController.strip?.row.drag, "bottom strip drag")
      let bottomStripFrame = try ctx.unwrap(frame("sidebar"), "bottom strip frame")
      let bBotPill = try ctx.unwrap(pill(b.id), "b pill on bottom strip")
      let botDrag = await E2EDragGesture.begin(at: NSPoint(x: bBotPill.midX, y: bBotPill.midY), in: w)
      await botDrag.move(to: NSPoint(x: bBotPill.midX + 14, y: bBotPill.midY), duration: 0.1)
      try await ctx.waitUntil("M7: sideCard drop frame visible on bottom strip", timeout: 3) {
        app.sidebar.dropFrames.sideCard != nil
      }
      let sideCard = try ctx.unwrap(app.sidebar.dropFrames.sideCard, "sideCard frame")
      let stripTopLeftMinY = height - bottomStripFrame.maxY
      let cardEdgeTopLeftY = sideCard.maxY - 2
      let distanceFromStrip = stripTopLeftMinY - cardEdgeTopLeftY
      try ctx.require(distanceFromStrip > 0 && distanceFromStrip <= max(StripDrag.backOnStripSlop, ShellGeometry.stripCardGap + 2.5),
                      "M7: card edge point is \(distanceFromStrip) pt above bottom strip (gap \(ShellGeometry.stripCardGap) pt + 2 pt inside card)")
      let cardEdgeWin = NSPoint(x: sideCard.midX, y: height - cardEdgeTopLeftY)
      await botDrag.move(to: cardEdgeWin, duration: 0.25)
      do {
        try await ctx.waitUntil("M7/D69: uncovered sideCard 6 pt above bottom strip hands off and lights", timeout: 3) {
          bottomStripDrag.handedOff && app.sidebar.tabDrag?.hoveredTarget == .splitScreen(toSide: true)
        }
      } catch {
        await botDrag.release()
        throw error
      }
      await botDrag.release()
      try await ctx.waitUntil("M7/D69: b moved to Side from 6 pt bottom card edge", timeout: 3) {
        b.displayInSideView && !app.sidebar.isDragging && !bottomStripDrag.showsDropAreas
      }
      app.actions.sendPagesAcross([b, e], toSide: false)
      app.rightPanel.showing = false
      app.sidebarPlacement = .top
      try await ctx.waitUntil("back at top strip", timeout: 3) {
        guard let f = frame("sidebar") else { return false }
        return abs(f.maxY - height) < 1.5
      }
      try await self.sidebarAtRest(ctx, in: w)

      // 3. Prepare otherWS with Downloads open -> select an attached Main+Side pair
      // (so otherWS genuinely saves beforePair = Downloads). Switching to otherWS during a handed-off (and local)
      // strip drag with hover split open cancels synchronously (no tear-out at switch boundary), keeps otherWS's real
      // Side pair visible, AND leaving otherWS's pair later restores otherWS's saved Downloads panel.
      let otherMain = try ctx.unwrap(app.actions.createTab(in: otherWS, url: try ctx.fixture("/nav/a.html"), switchToTab: true),
                                     "otherWS main page")
      let otherSide = try ctx.unwrap(app.actions.createTab(in: otherWS, url: try ctx.fixture("/nav/b.html"), switchToTab: false),
                                     "otherWS side page")
      let otherUnpaired = try ctx.unwrap(app.actions.createTab(in: otherWS, url: try ctx.fixture("/nav/c.html"), switchToTab: false),
                                         "otherWS unpaired page")
      app.actions.goToWorkspace(otherWS)
      app.actions.goToTab(otherMain)
      app.actions.attach(otherSide, to: otherMain)
      try await ctx.waitUntil("F3: otherWS pair established", timeout: 3) {
        otherWS.primaryTab === otherMain && otherWS.attachedSide(of: otherMain) === otherSide && otherWS.secondaryTab === otherSide
      }
      // Show unpaired page + Downloads, then select the pair so otherWS.liveState.beforePair saves visible Downloads.
      app.actions.goToTab(otherUnpaired)
      app.rightPanel.sideViewType = .downloadManager
      app.rightPanel.showing = true
      try await ctx.waitUntil("F3: Downloads open on otherWS before entering pair", timeout: 3) {
        app.rightPanel.showing && app.rightPanel.sideViewType == .downloadManager
      }
      app.actions.goToTab(otherMain)
      try await ctx.waitUntil("F3: entering otherWS pair shows Side and saves Downloads", timeout: 3) {
        otherWS.primaryTab === otherMain && otherWS.secondaryTab === otherSide
          && app.rightPanel.showing && app.rightPanel.sideViewType == .sideWebView
          && otherWS.liveState.beforePair?.panel == RightPanelShown(showing: true, view: .downloadManager)
      }
      app.actions.goToWorkspace(ws)
      app.actions.goToTab(a)
      app.rightPanel.showHover = false
      app.rightPanel.showing = false
      try await ctx.waitUntil("F3: back in ws with right panel closed", timeout: 3) {
        app.currentWorkspace === ws && !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("c pill", timeout: 3) { pill(c.id) }
      let topStrip = try ctx.unwrap(frame("sidebar"), "top strip frame")
      let topStripDrag = try ctx.unwrap(app.dragController.strip?.row.drag, "top strip drag")
      let cPillT13 = try ctx.unwrap(pill(c.id), "c pill for workspace-switch cancel")
      let cStart = NSPoint(x: cPillT13.midX, y: cPillT13.midY)
      post(.leftMouseDown, at: cStart)
      await ctx.sleep(0.1)
      post(.leftMouseDragged, at: NSPoint(x: cStart.x, y: topStrip.minY - 120))
      try await ctx.waitUntil("T13: c handed off with hover split before workspace switch", timeout: 3) {
        topStripDrag.handedOff && app.sidebar.isDragging && app.rightPanel.showing && app.rightPanel.showHover
      }
      app.actions.goToWorkspace(otherWS)
      // Immediate exterior release right at the switch boundary (before queued observation flush).
      post(.leftMouseUp, at: NSPoint(x: -100, y: cStart.y))
      try await ctx.waitUntil("T13: workspace switch cancels handed-off strip drag", timeout: 3) {
        !app.sidebar.isDragging && !topStripDrag.showsDropAreas
      }
      _ = await ctx.poll(timeout: 1) {
        otherWS.secondaryTab === otherSide && app.rightPanel.showing && !app.rightPanel.showHover
          && app.rightPanel.sideViewType == .sideWebView
      }
      try await self.sidebarAtRest(ctx, in: w)
      ctx.expect(c.liveState.miniWindowID == nil, "T13: releasing outside at workspace switch boundary opens no mini-window")
      ctx.expect(otherWS.secondaryTab === otherSide && app.rightPanel.showing && !app.rightPanel.showHover
                 && app.rightPanel.sideViewType == .sideWebView,
                 "F3: workspace switch from handed-off hover drag preserves destination workspace's real Side pair",
                 "showing=\(app.rightPanel.showing) hover=\(app.rightPanel.showHover) view=\(app.rightPanel.sideViewType)")
      // Now leave otherWS's pair: must restore its previously saved visible Downloads panel.
      app.actions.goToTab(otherUnpaired)
      try await ctx.waitUntil("F3: leaving destination pair after handed-off switch restores saved Downloads", timeout: 3) {
        otherWS.primaryTab === otherUnpaired && app.rightPanel.showing && app.rightPanel.sideViewType == .downloadManager
      }

      // Re-enter otherWS's pair with Downloads open, then verify local-only hover drag switch preserves saved Downloads too.
      app.actions.goToTab(otherMain)
      try await ctx.waitUntil("F3 local: otherWS pair active with saved Downloads", timeout: 3) {
        otherWS.primaryTab === otherMain && app.rightPanel.showing && app.rightPanel.sideViewType == .sideWebView
          && otherWS.liveState.beforePair?.panel == RightPanelShown(showing: true, view: .downloadManager)
      }
      app.actions.goToWorkspace(ws)
      app.actions.goToTab(a)
      app.rightPanel.showHover = false
      app.rightPanel.showing = false
      try await ctx.waitUntil("F3 local: ws closed", timeout: 3) {
        app.currentWorkspace === ws && !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("c pill local", timeout: 3) { pill(c.id) }
      let cPillLocal = try ctx.unwrap(pill(c.id), "c pill for local workspace-switch cancel")
      let cLocalStart = NSPoint(x: cPillLocal.midX, y: cPillLocal.midY)
      post(.leftMouseDown, at: cLocalStart)
      await ctx.sleep(0.1)
      post(.leftMouseDragged, at: NSPoint(x: cLocalStart.x + 14, y: cLocalStart.y))
      try await ctx.waitUntil("F3 local: hover split open on local strip drag", timeout: 3) {
        topStripDrag.isDragging && !topStripDrag.handedOff && app.rightPanel.showing && app.rightPanel.showHover
      }
      app.actions.goToWorkspace(otherWS)
      post(.leftMouseUp, at: cLocalStart)
      try await ctx.waitUntil("F3 local: local strip drag canceled", timeout: 3) {
        !topStripDrag.showsDropAreas && !app.sidebar.isDragging
      }
      _ = await ctx.poll(timeout: 1) {
        otherWS.secondaryTab === otherSide && app.rightPanel.showing && !app.rightPanel.showHover
          && app.rightPanel.sideViewType == .sideWebView
      }
      try await self.sidebarAtRest(ctx, in: w)
      ctx.expect(!topStripDrag.showsDropAreas && !app.sidebar.isDragging, "F3 local: local strip drag canceled")
      ctx.expect(otherWS.secondaryTab === otherSide && app.rightPanel.showing && !app.rightPanel.showHover
                 && app.rightPanel.sideViewType == .sideWebView,
                 "F3 local: workspace switch from local hover drag preserves destination workspace's real Side pair",
                 "showing=\(app.rightPanel.showing) hover=\(app.rightPanel.showHover) view=\(app.rightPanel.sideViewType)")
      app.actions.goToTab(otherUnpaired)
      try await ctx.waitUntil("F3 local: leaving destination pair after local switch restores saved Downloads", timeout: 3) {
        otherWS.primaryTab === otherUnpaired && app.rightPanel.showing && app.rightPanel.sideViewType == .downloadManager
      }

      app.actions.goToWorkspace(ws)
      app.rightPanel.showHover = false
      app.rightPanel.showing = false
      try await ctx.waitUntil("T13: back in ws", timeout: 3) {
        app.currentWorkspace === ws && !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("d pill", timeout: 3) { pill(d.id) }
      let dPillT13 = try ctx.unwrap(pill(d.id), "d pill for layout-switch cancel")
      let dStart = NSPoint(x: dPillT13.midX, y: dPillT13.midY)
      post(.leftMouseDown, at: dStart)
      await ctx.sleep(0.1)
      post(.leftMouseDragged, at: NSPoint(x: dStart.x, y: topStrip.minY - 120))
      try await ctx.waitUntil("T13: d handed off before layout switch", timeout: 3) {
        topStripDrag.handedOff && app.sidebar.isDragging
      }
      app.sidebarPlacement = .left
      try await ctx.waitUntil("T13: switching strip to column cancels handed-off strip drag", timeout: 3) {
        !app.sidebar.isDragging && !topStripDrag.showsDropAreas
      }
      post(.leftMouseUp, at: NSPoint(x: -100, y: dStart.y))
      try await self.sidebarAtRest(ctx, in: w)
      ctx.expect(d.liveState.miniWindowID == nil, "T13: releasing outside after layout switch opens no mini-window")
      app.sidebarPlacement = .top
    }

    // An external title drag whose first strip point lands directly in the middle
    // of an empty inline Pin cell (bottom strip) or a scrolled sticky Main Pin box lights on first hit and pins.
    // In front: the main window's title takes no first click, so in a window that isn't key a press on it only makes the
    // window key and carries nothing (as the page address specs, which drag the title too).
    s.test("sidebar at the top and bottom: Round 4 — title arriving directly on inline and sticky Pin arms on first hit",
           timeout: 120, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let names = (1...36).map { "p\($0)" }
      let t = try await self.topStrip(ctx, tree: names.map { ($0, []) }, folder: [])
      let (app, w) = (t.app, t.w)
      app.actions.removeFolder(t.folder)
      let pages = try names.map { try t.page($0) }
      let p1 = pages[0]
      let pLast = try ctx.unwrap(pages.last, "last Main page")
      ctx.onCleanup {
        for tab in pages where tab.pinned { app.actions.togglePin(tab, notify: false) }
        app.rightPanel.showHover = false
        app.rightPanel.showing = false
        app.sidebarPlacement = .top
      }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func post(_ type: NSEvent.EventType, at p: NSPoint) {
        if let ev = E2EInput.mouseEvent(type, at: p, in: w, pressure: type == .leftMouseUp ? 0 : 1) {
          E2EInput.dispatch(ev)
        }
      }

      // 1. Bottom strip, empty inline Pin box: hold clear of the strip until strip.pin.cell exists, then send a single
      // drag event directly to its center and release without any horizontal travel across the cell.
      app.sidebarPlacement = .bottom
      app.actions.goToTab(p1)
      app.rightPanel.showHover = false
      app.rightPanel.showing = false
      try await ctx.waitUntil("Bug 11: bottom strip docked and title visible", timeout: 3) {
        guard let s = frame("sidebar") else { return false }
        return abs(s.minY) < 1.5 && frame("topbar.title.\(p1.id.uuidString)") != nil
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("p1 title", timeout: 3) { frame("topbar.title.\(p1.id.uuidString)") }
      let bottomStripDrag = try ctx.unwrap(app.dragController.strip?.row.drag, "bottom strip drag")
      let title1 = try ctx.unwrap(frame("topbar.title.\(p1.id.uuidString)"), "p1 title on bottom strip")
      let t1Start = NSPoint(x: title1.midX, y: title1.midY)
      post(.leftMouseDown, at: t1Start)
      await ctx.sleep(0.08)
      post(.leftMouseDragged, at: NSPoint(x: t1Start.x + 12, y: t1Start.y))
      try await ctx.waitUntil("Bug 11: title drag started clear of bottom strip with inline Pin cell shown", timeout: 3) {
        app.sidebar.addressDragTabID == p1.id && frame("strip.pin.cell") != nil && bottomStripDrag.isExternal
      }
      let inlinePin = try ctx.unwrap(frame("strip.pin.cell"), "bottom inline Pin cell")
      let inlineMid = NSPoint(x: inlinePin.midX, y: inlinePin.midY)
      post(.leftMouseDragged, at: inlineMid)
      try await ctx.waitUntil("Bug 11: title arriving directly on bottom inline Pin lights on first hit", timeout: 2) {
        bottomStripDrag.overPinCell && bottomStripDrag.overPin
      }
      post(.leftMouseUp, at: inlineMid)
      try await ctx.waitUntil("Bug 11: first-hit release on bottom inline Pin pins p1", timeout: 3) {
        p1.pinned && !app.sidebar.isDragging && !bottomStripDrag.showsDropAreas
      }
      try await self.sidebarAtRest(ctx, in: w)

      // 2. Scrolled sticky Main Pin box with existing pin p1 scrolled off left: start unpinned pLast's title drag
      // clear of the strip, wait for strip.pin.stuck, then send a single drag point directly into its center.
      app.actions.goToTab(pLast)
      try await ctx.waitUntil("Bug 11 sticky: pLast title visible", timeout: 3) {
        frame("topbar.title.\(pLast.id.uuidString)") != nil
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("pLast title", timeout: 3) { frame("topbar.title.\(pLast.id.uuidString)") }
      let lastPillView = try ctx.unwrap(E2EViewFrames.taggedView("strip.pill.\(pLast.id.uuidString)", in: w), "pLast pill view")
      let scroll = try ctx.unwrap(lastPillView.enclosingScrollView, "strip scroll view")
      let doc = try ctx.unwrap(scroll.documentView, "strip scroll document view")
      let maxScrollX = max(0, doc.bounds.width - scroll.contentView.bounds.width)
      try ctx.require(maxScrollX > 40, "Bug 11 sticky: strip overflows enough to scroll past pinned rule (\(maxScrollX))")
      scroll.contentView.scroll(to: NSPoint(x: maxScrollX, y: 0))
      scroll.reflectScrolledClipView(scroll.contentView)
      try await ctx.waitUntil("Bug 11 sticky: pinned rule scrolled off left", timeout: 3) {
        E2EViewFrames.visibleFrame("strip.pinnedRule", in: w) == nil
      }
      try await ctx.waitUntilSteady("pLast title after scroll", timeout: 3) { frame("topbar.title.\(pLast.id.uuidString)") }
      try ctx.require(E2EViewFrames.visibleFrame("strip.pinnedRule", in: w) == nil,
                      "Bug 11 sticky: pinned rule scrolled off left")
      let titleLast = try ctx.unwrap(frame("topbar.title.\(pLast.id.uuidString)"), "pLast title")
      let tLastStart = NSPoint(x: titleLast.midX, y: titleLast.midY)
      post(.leftMouseDown, at: tLastStart)
      await ctx.sleep(0.08)
      post(.leftMouseDragged, at: NSPoint(x: tLastStart.x + 12, y: tLastStart.y))
      try await ctx.waitUntil("Bug 11 sticky: sticky Main Pin box shown for external title drag", timeout: 3) {
        app.sidebar.addressDragTabID == pLast.id && E2EViewFrames.visibleFrame("strip.pin.stuck", in: w) != nil
      }
      let stuckPin = try ctx.unwrap(E2EViewFrames.visibleFrame("strip.pin.stuck", in: w), "sticky Main Pin box")
      let stuckMid = NSPoint(x: stuckPin.midX, y: stuckPin.midY)
      post(.leftMouseDragged, at: stuckMid)
      try await ctx.waitUntil("Bug 11 sticky: title arriving directly on sticky Main Pin box lights on first hit", timeout: 2) {
        bottomStripDrag.overPin
      }
      post(.leftMouseUp, at: stuckMid)
      try await ctx.waitUntil("Bug 11 sticky: first-hit release on sticky Main Pin box pins pLast", timeout: 3) {
        pLast.pinned && !app.sidebar.isDragging && !bottomStripDrag.showsDropAreas
      }
    }

    // 1) R5: fresh window created in left layout then switched to bottom strip, and fresh window born directly in
    //    bottom strip — the VERY FIRST drag (before any shared drag) registers Side/Main/Attach cards immediately and
    //    commits at 6 pt above the strip.
    // 2) M5 controlled clock: driving the real title->empty-Side tracking decision with a controlled monotonic clock at
    //    249 ms (stays unarmed, release keeps Main) vs 250 ms (arms immediately on first entry, release moves to Side
    //    and closes hover, Undo returns to Main with panel closed).
    s.test("sidebar at the top and bottom: Round 6 — fresh-window first strip drag hits pane/Attach cards (R5) and controlled-clock M5 at 249/250 ms",
           timeout: 150, requires: [.shellDriver, .fixtures]) { ctx in
      let t = try await self.topStrip(ctx, tree: [("a", []), ("b", []), ("c", [])], folder: [])
      let (app, w, ws) = (t.app, t.w, t.workspace)
      app.actions.removeFolder(t.folder)
      let a = try t.page("a")
      let r5WS1 = app.actions.createWorkspace(title: "R5 LeftToBottom", icon: "star", goTo: false)
      let r5WS2 = app.actions.createWorkspace(title: "R5 FreshBottom", icon: "flame", goTo: false)
      var freshWin1: AppState?
      var freshWin2: AppState?
      ctx.onCleanup {
        if let freshWin1, !freshWin1.isClosed { freshWin1.window?.close() }
        if let freshWin2, !freshWin2.isClosed { freshWin2.window?.close() }
        app.dragController.clock = { CACurrentMediaTime() }
        app.dragController.strip?.row.drag.clock = { CACurrentMediaTime() }
        if a.displayInSideView { app.actions.toggleTabInSideView(a) }
        app.rightPanel.showHover = false
        app.rightPanel.showing = false
        app.actions.deleteWorkspace(r5WS1, undoable: false)
        app.actions.deleteWorkspace(r5WS2, undoable: false)
        app.sidebarPlacement = .top
        w.makeKeyAndOrderFront(nil)
      }

      // 1a. R5: fresh window created in `.left`, switched to `.bottom` with Side open — FIRST EVER drag hits sideCard
      // at 6 pt above the strip (no prior shared drag).
      let m1 = try ctx.unwrap(app.actions.createTab(in: r5WS1, url: try ctx.fixture("/nav/a.html"), switchToTab: true), "r5WS1 m1")
      let m2 = try ctx.unwrap(app.actions.createTab(in: r5WS1, url: try ctx.fixture("/nav/b.html"), switchToTab: false), "r5WS1 m2")
      let s1 = try ctx.unwrap(app.actions.createTab(in: r5WS1, url: try ctx.fixture("/nav/c.html"), switchToTab: false), "r5WS1 s1")
      app.actions.sendPagesAcross([s1], toSide: true)
      app.sidebarPlacement = .left
      try await ctx.waitUntil("R5: left layout active", timeout: 3) { !app.sidebar.stripMounted }
      try await self.sidebarAtRest(ctx, in: w)
      let win1 = app.services.windows.openWindow(showing: r5WS1, frame: w.frame, makeKey: true)
      freshWin1 = win1
      let w1 = try ctx.unwrap(win1.window, "fresh window 1")
      let h1 = try ctx.unwrap(w1.contentView, "w1 content").bounds.height
      win1.actions.goToTab(m1)
      win1.rightPanel.sideViewType = .sideWebView
      win1.rightPanel.showing = true
      try await ctx.waitUntil("R5 win1: open in left layout with Side showing", timeout: 3) {
        win1.rightPanel.showing && win1.rightPanel.sideViewType == .sideWebView && !win1.sidebar.stripMounted
      }
      // Switch to bottom strip on this fresh window before ANY drag has occurred.
      app.sidebarPlacement = .bottom
      try await ctx.waitUntil("R5 win1: bottom strip mounted", timeout: 3) {
        guard let f = E2EViewFrames.frame("sidebar", in: w1) else { return false }
        return abs(f.minY) < 1.5 && win1.sidebar.stripMounted
      }
      try await self.sidebarAtRest(ctx, in: w1)
      try await ctx.waitUntilSteady("m2 pill in fresh win1", timeout: 3) {
        E2EViewFrames.frame("strip.pill.\(m2.id.uuidString)", in: w1)
      }
      let m2Pill = try ctx.unwrap(E2EViewFrames.frame("strip.pill.\(m2.id.uuidString)", in: w1), "m2 pill in fresh win1")
      let g1 = await E2EDragGesture.begin(at: NSPoint(x: m2Pill.midX, y: m2Pill.midY), in: w1)
      await g1.move(to: NSPoint(x: m2Pill.midX + 14, y: m2Pill.midY), duration: 0.1)
      try await ctx.waitUntil("R5 win1: FIRST strip lift immediately registers sideCard", timeout: 3) {
        win1.sidebar.dropFrames.sideCard != nil && !win1.sidebar.isDragging
      }
      let sideCard1 = try ctx.unwrap(win1.sidebar.dropFrames.sideCard, "win1 sideCard")
      await g1.move(to: NSPoint(x: sideCard1.midX, y: h1 - (sideCard1.maxY - 2)), duration: 0.2)
      try await ctx.waitUntil("R5 win1: 6 pt above bottom strip hands off to sideCard", timeout: 3) {
        win1.sidebar.tabDrag?.hoveredTarget == .splitScreen(toSide: true)
      }
      await g1.release()
      try await ctx.waitUntil("R5 win1: first drag committed m2 to Side", timeout: 3) {
        m2.displayInSideView && !win1.sidebar.isDragging
      }
      w1.close()
      freshWin1 = nil
      try await ctx.waitUntil("R5 win1 closed", timeout: 3) { !w1.isVisible }

      // 1b. R5: fresh window born DIRECTLY in `.bottom` — FIRST EVER drag registers Attach (`pairCard`) immediately
      // with Side closed, and then registers `mainCard` immediately with Side open.
      let n1 = try ctx.unwrap(app.actions.createTab(in: r5WS2, url: try ctx.fixture("/nav/a.html"), switchToTab: true), "r5WS2 n1")
      let n2 = try ctx.unwrap(app.actions.createTab(in: r5WS2, url: try ctx.fixture("/nav/b.html"), switchToTab: false), "r5WS2 n2")
      let ns1 = try ctx.unwrap(app.actions.createTab(in: r5WS2, url: try ctx.fixture("/nav/c.html"), switchToTab: false), "r5WS2 ns1")
      app.actions.sendPagesAcross([ns1], toSide: true)
      try ctx.require(app.sidebarPlacement == .bottom, "still in bottom strip before opening fresh win2")
      let win2 = app.services.windows.openWindow(showing: r5WS2, frame: w.frame, makeKey: true)
      freshWin2 = win2
      let w2 = try ctx.unwrap(win2.window, "fresh window 2")
      let h2 = try ctx.unwrap(w2.contentView, "w2 content").bounds.height
      win2.actions.goToTab(n1)
      win2.rightPanel.showHover = false
      win2.rightPanel.showing = false
      try await ctx.waitUntil("R5 win2: born directly in bottom strip with Side closed", timeout: 3) {
        guard let f = E2EViewFrames.frame("sidebar", in: w2) else { return false }
        return abs(f.minY) < 1.5 && win2.sidebar.stripMounted && !win2.rightPanel.showing && !win2.rightPanel.isShowingOrOpening
      }
      try await self.sidebarAtRest(ctx, in: w2)
      try await ctx.waitUntilSteady("n2 pill in fresh win2", timeout: 3) {
        E2EViewFrames.frame("strip.pill.\(n2.id.uuidString)", in: w2)
      }
      let n2Pill = try ctx.unwrap(E2EViewFrames.frame("strip.pill.\(n2.id.uuidString)", in: w2), "n2 pill in fresh win2")
      let g2 = await E2EDragGesture.begin(at: NSPoint(x: n2Pill.midX, y: n2Pill.midY), in: w2)
      await g2.move(to: NSPoint(x: n2Pill.midX + 14, y: n2Pill.midY), duration: 0.1)
      try await ctx.waitUntil("R5 win2: FIRST strip lift in fresh bottom window immediately registers pairCard", timeout: 3) {
        win2.sidebar.dropFrames.pairCard != nil && !win2.sidebar.isDragging
      }
      let pairCard2 = try ctx.unwrap(win2.sidebar.dropFrames.pairCard, "win2 pairCard")
      let sideHover2 = try ctx.unwrap(win2.sidebar.dropFrames.splitScreen, "win2 hover splitScreen")
      let pairX2 = (pairCard2.minX + sideHover2.minX) / 2
      await g2.move(to: NSPoint(x: pairX2, y: h2 - (pairCard2.maxY - 2)), duration: 0.2)
      try await ctx.waitUntil("R5 win2: 6 pt above bottom strip hands off to pairCard", timeout: 3) {
        win2.sidebar.tabDrag?.hoveredTarget == .pairWithMain
      }
      await g2.release()
      try await ctx.waitUntil("R5 win2: first drag attached n2 to n1", timeout: 3) {
        r5WS2.attachedSide(of: n1) === n2 && !win2.sidebar.isDragging
      }
      // Also check open Main card (`mainCard`) for a loose Side pill on win2.
      win2.actions.detach(n2)
      win2.actions.goToTab(ns1)
      win2.rightPanel.sideViewType = .sideWebView
      win2.rightPanel.showing = true
      try await ctx.waitUntil("R5 win2: Side open on loose ns1", timeout: 3) {
        win2.rightPanel.showing && win2.rightPanel.sideViewType == .sideWebView && ns1.displayInSideView
      }
      try await self.sidebarAtRest(ctx, in: w2)
      try await ctx.waitUntilSteady("ns1 Side pill", timeout: 3) {
        E2EViewFrames.frame("strip.pill.\(ns1.id.uuidString)", in: w2)
      }
      let ns1Pill = try ctx.unwrap(E2EViewFrames.frame("strip.pill.\(ns1.id.uuidString)", in: w2), "ns1 Side pill")
      let g3 = await E2EDragGesture.begin(at: NSPoint(x: ns1Pill.midX, y: ns1Pill.midY), in: w2)
      await g3.move(to: NSPoint(x: ns1Pill.midX - 14, y: ns1Pill.midY), duration: 0.1)
      try await ctx.waitUntil("R5 win2: Side lift immediately registers mainCard", timeout: 3) {
        win2.sidebar.dropFrames.mainCard != nil && !win2.sidebar.isDragging
      }
      let mainCard2 = try ctx.unwrap(win2.sidebar.dropFrames.mainCard, "win2 mainCard")
      await g3.move(to: NSPoint(x: mainCard2.midX, y: h2 - (mainCard2.maxY - 2)), duration: 0.2)
      try await ctx.waitUntil("R5 win2: 6 pt above bottom strip hands off to mainCard", timeout: 3) {
        win2.sidebar.tabDrag?.hoveredTarget == .splitScreen(toSide: false)
      }
      await g3.release()
      try await ctx.waitUntil("R5 win2: ns1 moved to Main", timeout: 3) { !ns1.displayInSideView && !win2.sidebar.isDragging }
      w2.close()
      freshWin2 = nil
      w.makeKeyAndOrderFront(nil)
      app.sidebarPlacement = .top
      try await ctx.waitUntil("back on top strip in main window", timeout: 3) {
        guard let f = E2EViewFrames.frame("sidebar", in: w) else { return false }
        return abs(f.maxY - (w.contentView?.bounds.height ?? 0)) < 1.5 && app.sidebar.stripMounted
      }
      try await self.sidebarAtRest(ctx, in: w)

      // 2. M5 controlled-clock proof (249 ms vs 250 ms): drive the real title->empty-Side tracking decision with fixed
      // geometry and a controlled monotonic clock, sampling `overSideCell` synchronously right after processing the
      // single entry event (before any timer or mouse-up can run).
      let stripDrag = try ctx.unwrap(app.dragController.strip?.row.drag, "main strip drag")
      var clockNow: TimeInterval = 1000.0
      app.dragController.clock = { clockNow }
      stripDrag.clock = { clockNow }
      defer {
        app.dragController.clock = { CACurrentMediaTime() }
        stripDrag.clock = { CACurrentMediaTime() }
      }
      app.actions.goToTab(a)
      app.rightPanel.showHover = false
      app.rightPanel.showing = false
      try await ctx.waitUntil("M5 clock: panel closed and Side empty", timeout: 3) {
        ws.primaryTab === a && ws.secondaryTabs.isEmpty && !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening
      }
      try await self.sidebarAtRest(ctx, in: w)

      // 2a. First Side entry at exactly 249 ms: must stay unarmed; releasing keeps a in Main and closes hover panel.
      clockNow = 1000.0
      try ctx.require(app.dragController.beginAddressDrag(a), "M5 clock 249ms: began title drag")
      try await ctx.waitUntil("M5 clock 249ms: strip.side.cell laid out", timeout: 3) {
        E2EViewFrames.frame("strip.side.cell", in: w) != nil
      }
      let sideCell249 = try ctx.unwrap(E2EViewFrames.frame("strip.side.cell", in: w), "side cell at 249 ms")
      let sideMid249 = NSPoint(x: sideCell249.midX, y: sideCell249.midY)
      try ctx.require(!stripDrag.overSideCell, "M5 clock 249ms: Side cell starts unarmed before entry")
      clockNow = 1000.249
      let drag249 = try ctx.unwrap(E2EInput.mouseEvent(.leftMouseDragged, at: sideMid249, in: w), "249 ms drag event")
      let up249 = try ctx.unwrap(E2EInput.mouseEvent(.leftMouseUp, at: sideMid249, in: w, pressure: 0), "249 ms up event")
      app.dragController.handleDragged(drag249)
      let litAt249 = stripDrag.overSideCell
      app.dragController.handleMouseUp(up249)
      ctx.expect(!litAt249, "M5 clock 249ms: empty Side stays unarmed immediately after first entry at 249 ms")
      ctx.expect(!a.displayInSideView && ws.secondaryTab == nil && !app.sidebar.isDragging,
                 "M5 clock 249ms: release at 249 ms keeps a in Main")
      try await ctx.waitUntil("M5 clock 249ms: release at 249 ms closes provisional hover panel", timeout: 3) {
        !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening && !app.rightPanel.showHover
      }
      try await self.sidebarAtRest(ctx, in: w)

      // 2b. First Side entry at exactly 250 ms: must arm immediately; release moves a to Side and closes hover; Undo
      // returns a to Main with panel closed.
      clockNow = 2000.0
      try ctx.require(app.dragController.beginAddressDrag(a), "M5 clock 250ms: began title drag")
      try await ctx.waitUntil("M5 clock 250ms: strip.side.cell laid out", timeout: 3) {
        E2EViewFrames.frame("strip.side.cell", in: w) != nil
      }
      let sideCell250 = try ctx.unwrap(E2EViewFrames.frame("strip.side.cell", in: w), "side cell at 250 ms")
      let sideMid250 = NSPoint(x: sideCell250.midX, y: sideCell250.midY)
      try ctx.require(!stripDrag.overSideCell, "M5 clock 250ms: Side cell starts unarmed before entry")
      clockNow = 2000.250
      let drag250 = try ctx.unwrap(E2EInput.mouseEvent(.leftMouseDragged, at: sideMid250, in: w), "250 ms drag event")
      let up250 = try ctx.unwrap(E2EInput.mouseEvent(.leftMouseUp, at: sideMid250, in: w, pressure: 0), "250 ms up event")
      app.dragController.handleDragged(drag250)
      let litAt250 = stripDrag.overSideCell
      app.dragController.handleMouseUp(up250)
      ctx.expect(litAt250, "M5 clock 250ms: empty Side arms immediately on first entry at 250 ms")
      ctx.expect(a.displayInSideView && ws.secondaryTab === a && !app.sidebar.isDragging,
                 "M5 clock 250ms: release at 250 ms commits a to Side")
      try await ctx.waitUntil("M5 clock 250ms / Decision 1: release at 250 ms keeps split open showing a", timeout: 3) {
        app.rightPanel.showing && !app.rightPanel.showHover && app.rightPanel.sideViewType == .sideWebView
      }
      app.undo()
      try await ctx.waitUntil("M5 clock 250ms: Undo returns a to Main with right panel closed", timeout: 3) {
        !a.displayInSideView && ws.secondaryTab == nil && !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening
      }
    }

    // Bar: background Main page dragged into populated Side (split closed) keeps split open
    // showing the moved page and Undo closes the panel; canceled drag closes the drag-opened hover preview (2026-12-07).
    s.test("sidebar at the top and bottom: Round 7 — bar background Side drop keeps split open with Undo and cancel closes hover preview",
           timeout: 120, requires: [.shellDriver, .fixtures]) { ctx in
      let t = try await self.topStrip(ctx, tree: [("a", []), ("b", []), ("c", [])], folder: [])
      let (app, w, ws) = (t.app, t.w, t.workspace)
      app.actions.removeFolder(t.folder)
      let (a, b, c) = (try t.page("a"), try t.page("b"), try t.page("c"))
      ctx.onCleanup {
        for tab in [a, b, c] where tab.displayInSideView { app.actions.toggleTabInSideView(tab) }
        app.rightPanel.showHover = false
        app.rightPanel.showing = false
        app.sidebarPlacement = .top
      }
      @MainActor func pill(_ id: UUID) -> NSRect? { E2EViewFrames.frame("strip.pill.\(id.uuidString)", in: w) }

      app.actions.sendPagesAcross([b], toSide: true)
      app.actions.goToTab(a)
      app.rightPanel.showHover = false
      app.rightPanel.showing = false
      try await ctx.waitUntil("R7: split closed with b in Side and a in Main", timeout: 3) {
        b.displayInSideView && ws.secondaryTab === b && ws.primaryTab === a
          && !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("c and b pills", timeout: 3) { [pill(c.id), pill(b.id)] }

      // 1. Background Main c -> populated Side (b) on top bar with split closed: opens split showing c; Undo closes panel.
      let cPill = try ctx.unwrap(pill(c.id), "background c pill")
      let bSide = try ctx.unwrap(pill(b.id), "b Side pill")
      let gBg = await E2EDragGesture.begin(at: NSPoint(x: cPill.midX, y: cPill.midY), in: w)
      await gBg.move(to: NSPoint(x: cPill.midX + 14, y: cPill.midY), duration: 0.1)
      try await ctx.waitUntil("R7: hover split opened on bar lift", timeout: 3) {
        app.rightPanel.showing && app.rightPanel.showHover
      }
      await gBg.move(to: NSPoint(x: bSide.maxX - 4, y: bSide.midY), duration: 0.25)
      _ = await ctx.poll(timeout: 0.25) {
        app.dragController.strip?.row.drag.slotAfter == b.id || app.dragController.strip?.row.drag.slotBefore == b.id
      }
      await gBg.release()
      try await ctx.waitUntil("R7 Decision 1: background c dropped on populated Side keeps split open showing c", timeout: 3) {
        c.displayInSideView && ws.secondaryTab === c && ws.primaryTab === a
          && app.rightPanel.showing && !app.rightPanel.showHover && app.rightPanel.sideViewType == .sideWebView
      }
      try await self.sidebarAtRest(ctx, in: w)
      app.undo()
      try await ctx.waitUntil("R7 Decision 1: Undo restores b and closes right panel", timeout: 3) {
        !c.displayInSideView && ws.secondaryTab === b
          && !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening && !app.rightPanel.showHover
      }
      try await self.sidebarAtRest(ctx, in: w)

      // 2. Canceled drag on bottom bar: lifting c opens hover split; releasing back on c closes preview.
      app.sidebarPlacement = .bottom
      try await ctx.waitUntil("R7: bottom bar docked", timeout: 3) {
        guard let f = E2EViewFrames.frame("sidebar", in: w) else { return false }
        return abs(f.minY) < 1.5
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("c pill on bottom bar", timeout: 3) { pill(c.id) }
      let cBot = try ctx.unwrap(pill(c.id), "c pill on bottom bar")
      let gCancel = await E2EDragGesture.begin(at: NSPoint(x: cBot.midX, y: cBot.midY), in: w)
      await gCancel.move(to: NSPoint(x: cBot.midX + 14, y: cBot.midY), duration: 0.1)
      try await ctx.waitUntil("R7 cancel: hover split opened on bottom bar lift", timeout: 3) {
        app.rightPanel.showing && app.rightPanel.showHover
      }
      await gCancel.move(to: NSPoint(x: cBot.midX, y: cBot.midY), duration: 0.1)
      await gCancel.release()
      try await ctx.waitUntil("R7 cancel: canceled drag closes preview and leaves c in Main", timeout: 3) {
        !c.displayInSideView && !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening && !app.rightPanel.showHover
      }
    }

    // 1) N8: returning from shared content to an All Pages source row over the Side card (by move OR mouse-up alone)
    //    reclaims and reveals home without dropping into Side, while the Side card below the row stays reachable.
    // 2) N10: per-lift identity prevents a queued end/cancel from an earlier lost gesture from canceling or finishing
    //    a replacement lift started before the main queue drains.
    // 3) N12: synchronous exit clears sticky Main/Pin exclusion before a back-to-back return mouse-up (no repaint in
    //    between); and an empty-favorite-well row shift under a stationary pickup hand suppresses sticky labels there.
    s.test("sidebar at the top: Round 8 — All Pages source-row return (N8), per-lift monitor guard (N10), and synchronous/shifted sticky guard (N12)",
           timeout: 180, requires: [.shellDriver, .fixtures]) { ctx in
      let names = (1...36).map { "p\($0)" }
      let t = try await self.topStrip(ctx, tree: names.map { ($0, []) }, folder: [])
      let (app, w, ws) = (t.app, t.w, t.workspace)
      app.actions.removeFolder(t.folder)
      let pages = try names.map { try t.page($0) }
      let (p1, p2, p3, p8) = (pages[0], pages[1], pages[2], pages[7])
      let content = try ctx.unwrap(w.contentView, "content view")
      let stripDrag = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
      let priorRow = app.preferences.enableWorkspaceRow
      let savedFavorites = app.library.favorites(for: ws)
      var createdFavs: [BrowserTab] = []
      ctx.onCleanup {
        for tab in createdFavs where tab.isFavorite { app.library.removeFavorite(tab) }
        for tab in savedFavorites where !tab.isFavorite { _ = app.actions.makeFavorite(tab) }
        for tab in pages {
          if tab.pinned { app.actions.togglePin(tab, notify: false) }
          if tab.displayInSideView { app.actions.toggleTabInSideView(tab) }
        }
        app.sidebar.stripDropDown = nil
        app.rightPanel.showHover = false
        app.rightPanel.showing = false
        app.preferences.enableWorkspaceRow = priorRow
        app.workspaceRowSettingChanged()
        app.sidebarPlacement = .top
      }
      @MainActor func views<V: NSView>(_ type: V.Type, in root: NSView) -> [V] {
        (root as? V).map { [$0] } ?? root.subviews.flatMap { views(type, in: $0) }
      }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func rowFrame(_ page: BrowserTab) -> NSRect? { frame("strip.allPages.row.\(page.id.uuidString)") }
      @MainActor func openAllPages() async throws {
        if app.sidebar.stripDropDown != SidebarUIState.stripAllPagesID {
          app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
        }
        try await ctx.waitUntil("R8: All Pages open", timeout: 3) {
          rowFrame(p2) != nil && views(StripListPanel.self, in: content).first?.alphaValue == 1
        }
        try await self.taggedAtRest(ctx, "strip.allPages.list", in: w)
        try await ctx.waitUntilSteady("p2 row", timeout: 3) { rowFrame(p2) }
      }
      @MainActor func send(_ type: NSEvent.EventType, at point: NSPoint) throws {
        let ev = try ctx.unwrap(E2EInput.mouseEvent(type, at: point, in: w, pressure: type == .leftMouseUp ? 0 : 1), "mouse event")
        E2EInput.dispatch(ev, via: .send)
      }

      app.preferences.enableWorkspaceRow = true
      app.workspaceRowSettingChanged()
      app.actions.goToTab(p1)
      app.rightPanel.showHover = false
      app.rightPanel.showing = false
      try await self.sidebarAtRest(ctx, in: w)

      // --- 1. N8: All Pages source-row return over the right-hand Side card (move + mouse-up + Side reachability) ---
      try await openAllPages()
      let listBox = try ctx.unwrap(frame("strip.allPages.list"), "All Pages list frame")
      let p2Row = try ctx.unwrap(rowFrame(p2), "p2 row in All Pages")
      let p2Mid = NSPoint(x: p2Row.midX, y: p2Row.midY)
      // 1a. Lift p2, leave list into shared page content (over hover Side / neutral left), return via MOVE to p2's
      // source row (directly over the Side card), verify All Pages reveals and Side is NOT lit, then release.
      let gN8Move = await E2EDragGesture.begin(at: p2Mid, in: w, hold: 0.03)
      await gN8Move.move(to: NSPoint(x: listBox.minX - 60, y: p2Mid.y), duration: 0.15)
      try await ctx.waitUntil("N8a: handed off into shared content with list faded and Side target open", timeout: 3) {
        stripDrag.handedOff && app.sidebar.isDragging && app.sidebar.dropFrames.splitScreen != nil
          && (views(StripListPanel.self, in: content).first?.alphaValue ?? 1) < 0.2
      }
      let sideDropRect = try ctx.unwrap(app.sidebar.dropFrames.splitScreen, "hover Side card behind All Pages")
      try ctx.require(sideDropRect.contains(CGPoint(x: p2Mid.x, y: content.bounds.height - p2Mid.y)),
                      "N8a: p2 source row sits directly over the right-hand Side card")
      await gN8Move.move(to: p2Mid, duration: 0.2)
      try await ctx.waitUntil("N8a: returning by move to source row reclaims and reveals All Pages without lighting Side", timeout: 3) {
        !stripDrag.handedOff && !app.sidebar.isDragging && stripDrag.allPagesHome?.returned == true
          && (views(StripListPanel.self, in: content).first?.alphaValue ?? 0) > 0.8
      }
      await gN8Move.release()
      try await ctx.waitUntil("N8a: release on returned source row keeps p2 in Main and closes hover", timeout: 3) {
        !p2.displayInSideView && ws.secondaryTab == nil && !stripDrag.showsDropAreas
          && !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening
      }
      try await self.sidebarAtRest(ctx, in: w)

      // 1b. Leave list into shared content, then return via MOUSE-UP ALONE directly onto p2's source row (over Side
      // card): must NOT drop p2 onto the Side card behind it.
      try await openAllPages()
      let p2RowUp = try ctx.unwrap(rowFrame(p2), "p2 row for mouse-up return")
      let p2MidUp = NSPoint(x: p2RowUp.midX, y: p2RowUp.midY)
      let gN8Up = await E2EDragGesture.begin(at: p2MidUp, in: w, hold: 0.03)
      await gN8Up.move(to: NSPoint(x: listBox.minX - 60, y: p2MidUp.y), duration: 0.15)
      try await ctx.waitUntil("N8b: handed off into shared content", timeout: 3) {
        stripDrag.handedOff && app.sidebar.isDragging && app.sidebar.dropFrames.splitScreen != nil
      }
      // Single mouse-up directly back at p2's source row (no intermediate drag move back).
      try send(.leftMouseUp, at: p2MidUp)
      try await ctx.waitUntil("N8b: mouse-up alone on source row cancels cleanly instead of dropping into Side", timeout: 3) {
        !p2.displayInSideView && ws.secondaryTab == nil && !app.sidebar.isDragging && !stripDrag.showsDropAreas
          && !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening
      }
      try await self.sidebarAtRest(ctx, in: w)

      // 1c. Verify Side card BELOW p2's source row remains reachable after returning and leaving again.
      try await openAllPages()
      let p2RowReach = try ctx.unwrap(rowFrame(p2), "p2 row for Side reachability")
      let p2MidReach = NSPoint(x: p2RowReach.midX, y: p2RowReach.midY)
      let gN8Reach = await E2EDragGesture.begin(at: p2MidReach, in: w, hold: 0.03)
      await gN8Reach.move(to: NSPoint(x: listBox.minX - 60, y: p2MidReach.y), duration: 0.15)
      try await ctx.waitUntil("N8c: handed off", timeout: 3) {
        stripDrag.handedOff && app.sidebar.dropFrames.splitScreen != nil
      }
      await gN8Reach.move(to: p2MidReach, duration: 0.15)
      try await ctx.waitUntil("N8c: reclaimed at source row", timeout: 3) {
        !stripDrag.handedOff && stripDrag.allPagesHome?.returned == true
      }
      // Move below p2's source row onto the visible Side card: re-fades All Pages and lights Side card.
      let belowRow = NSPoint(x: p2MidReach.x, y: p2RowReach.minY - 80)
      await gN8Reach.move(to: belowRow, duration: 0.2)
      try await ctx.waitUntil("N8c: moving off source row onto Side card below re-hands off and lights Side", timeout: 3) {
        stripDrag.handedOff && app.sidebar.tabDrag?.hoveredTarget == .splitScreen(toSide: true)
      }
      await gN8Reach.release()
      try await ctx.waitUntil("N8c: Side card below source row commits p2 to Side", timeout: 3) {
        p2.displayInSideView && ws.secondaryTab === p2 && app.rightPanel.showing && !app.rightPanel.showHover
      }
      app.undo()
      try await ctx.waitUntil("N8c: Undo returns p2 to Main with panel closed", timeout: 3) {
        !p2.displayInSideView && ws.secondaryTab == nil && !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening
      }
      try await self.sidebarAtRest(ctx, in: w)

      // --- 2. N10: per-lift identity guards watchRelease's deferred block across a lost mouse-up + replacement lift ---
      try await openAllPages()
      let p3Row = try ctx.unwrap(rowFrame(p3), "p3 row for N10")
      let p3Start = NSPoint(x: p3Row.minX + p3Row.width * 0.3, y: p3Row.midY)
      // Start Gesture #1 and lose its mouse-up.
      try send(.leftMouseDown, at: p3Start)
      try send(.leftMouseDragged, at: NSPoint(x: p3Start.x + 14, y: p3Start.y))
      try ctx.require(stripDrag.lifted?.entry.id == p3.id && stripDrag.heldInList, "N10: Gesture #1 lifted in All Pages")
      let firstLiftID = try ctx.unwrap(stripDrag.activeLiftID, "N10: Gesture #1 liftID")
      // Synchronously deliver two events BEFORE the main queue drains:
      // 1) new .leftMouseDown (queues Gesture #1's deferred cancel AND synchronously cancels Gesture #1 in pressDown)
      // 2) .leftMouseDragged past 10 pt (starts replacement Gesture #2 immediately).
      try send(.leftMouseDown, at: p3Start)
      try send(.leftMouseDragged, at: NSPoint(x: p3Start.x + 16, y: p3Start.y))
      let secondLiftID = try ctx.unwrap(stripDrag.activeLiftID, "N10: Gesture #2 liftID")
      try ctx.require(secondLiftID != firstLiftID && stripDrag.lifted?.entry.id == p3.id, "N10: Gesture #2 replaced Gesture #1")
      // Now drain the main queue: Gesture #1's stale deferred cancel MUST NOT cancel Gesture #2.
      await E2EInput.settle(0.08)
      ctx.expect(stripDrag.activeLiftID == secondLiftID && stripDrag.lifted?.entry.id == p3.id && stripDrag.heldInList,
                 "N10: queued cancel from lost Gesture #1 does not cancel replacement Gesture #2")
      // Also verify a stale queued same-window .leftMouseUp from Gesture #2 does not finish a Gesture #3 started before drain.
      try send(.leftMouseUp, at: NSPoint(x: p3Start.x + 16, y: p3Start.y))
      try send(.leftMouseDown, at: p3Start)
      try send(.leftMouseDragged, at: NSPoint(x: p3Start.x + 15, y: p3Start.y))
      let thirdLiftID = try ctx.unwrap(stripDrag.activeLiftID, "N10: Gesture #3 liftID")
      try ctx.require(thirdLiftID != secondLiftID, "N10: Gesture #3 started before queue drain")
      await E2EInput.settle(0.08)
      ctx.expect(stripDrag.activeLiftID == thirdLiftID && stripDrag.lifted?.entry.id == p3.id,
                 "N10: queued mouse-up from Gesture #2 does not end replacement Gesture #3")
      try send(.leftMouseUp, at: p3Start)
      try await ctx.waitUntil("N10: drag ended", timeout: 3) { !stripDrag.showsDropAreas }
      try await self.sidebarAtRest(ctx, in: w)
      app.sidebar.stripDropDown = nil
      try await ctx.waitUntil("N10: All Pages closed", timeout: 3) { frame("strip.allPages.list") == nil }
      try await self.sidebarAtRest(ctx, in: w)

      // --- 3. N12: back-to-back shared exit + return mouse-up without repaint, and empty-well shifted-footprint pickup ---
      // 3a. Occupied favorite well + pinned p1 scrolled off left: lift p8 under guarded sticky footprint, then deliver
      // back-to-back `.leftMouseDragged` into shared content + `.leftMouseUp` on sticky Pin with ZERO paint in between.
      if app.library.favorites(for: ws).isEmpty,
         let fav = app.actions.addFavorite(url: try ctx.fixture("/nav/a.html"), title: "N12 Fav", open: false) {
        createdFavs.append(fav)
      }
      app.actions.togglePin(p1, notify: false)
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("p8 pill", timeout: 3) { frame("strip.pill.\(p8.id.uuidString)") }
      let p8Tag = "strip.pill.\(p8.id.uuidString)"
      let p8View = try ctx.unwrap(E2EViewFrames.taggedView(p8Tag, in: w)?.superview, "p8 pill view")
      let scroll = try ctx.unwrap(p8View.enclosingScrollView, "strip scroll view")
      let clip = scroll.contentView
      clip.scroll(to: NSPoint(x: p8View.frame.maxX - 26, y: clip.bounds.minY))
      scroll.reflectScrolledClipView(clip)
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("visible p8", timeout: 3) { E2EViewFrames.visibleFrame(p8Tag, in: w) }
      let vis8 = try ctx.unwrap(E2EViewFrames.visibleFrame(p8Tag, in: w), "visible p8 under sticky footprint")
      let press8 = NSPoint(x: vis8.minX + 12, y: vis8.midY)
      let gN12Fast = await E2EDragGesture.begin(at: press8, in: w)
      await gN12Fast.move(to: NSPoint(x: press8.x, y: press8.y - 11), duration: 0.1)
      try await ctx.waitUntil("N12a: p8 lifted under guarded footprint with sticky labels hidden", timeout: 3) {
        stripDrag.lifted?.entry.id == p8.id && frame("strip.mainLabel.stuck") == nil && frame("strip.pin.stuck") == nil
      }
      await ctx.sleep(0.2)
      try ctx.require(stripDrag.stuckSectionLabel == nil && stripDrag.pinLabel == nil,
                      "N12a: sticky Main and Pin hit rects start hidden under pickup")
      // Deliver exit into neutral shared content AND immediate return mouse-up onto sticky Pin synchronously (no paint!).
      try send(.leftMouseDragged, at: NSPoint(x: press8.x + 30, y: press8.y - 140))
      let pinAfterExit = stripDrag.pinLabel
      let stuckAfterExit = stripDrag.stuckSectionLabel
      ctx.expect(stripDrag.handedOff && stuckAfterExit != nil && pinAfterExit != nil,
                 "N12a: handoff synchronously clears pickup exclusion and populates sticky Main + Pin hit rects before paint")
      if let pinRect = pinAfterExit, let space = stripDrag.space {
        let pinWin = space.convert(NSPoint(x: pinRect.midX, y: pinRect.midY), to: nil)
        try send(.leftMouseUp, at: pinWin)
      } else {
        try send(.leftMouseUp, at: NSPoint(x: press8.x, y: press8.y - 11))
      }
      try await ctx.waitUntil("N12a: back-to-back return mouse-up without paint hits sticky Pin and pins p8", timeout: 3) {
        p8.pinned && !app.sidebar.isDragging && !stripDrag.showsDropAreas
      }
      app.actions.togglePin(p8, notify: false)
      try await self.sidebarAtRest(ctx, in: w)

      // 3b. Empty favorite well shifts `pills` origin right under a stationary pickup hand: no sticky label may pop in
      // under the stationary hand after the shift, and moving past the shifted footprint reveals it.
      for fav in app.library.favorites(for: ws) { app.library.removeFavorite(fav) }
      try await self.sidebarAtRest(ctx, in: w)
      try ctx.require(app.library.favorites(for: ws).isEmpty, "N12b: favorite well empty")
      let p12 = pages[11]
      let p12Tag = "strip.pill.\(p12.id.uuidString)"
      try await ctx.waitUntilSteady("p12 pill", timeout: 3) { frame(p12Tag) }
      let p12View = try ctx.unwrap(E2EViewFrames.taggedView(p12Tag, in: w)?.superview, "p12 pill view")
      clip.scroll(to: NSPoint(x: p12View.frame.maxX - 26, y: clip.bounds.minY))
      scroll.reflectScrolledClipView(clip)
      try await ctx.waitUntilSteady("probe pill", timeout: 3) { E2EViewFrames.visibleFrame(p12Tag, in: w) }
      // Measure the exact horizontal shift when `favoritesCell` opens at pickup.
      let pillsBeforeShift = scroll.convert(scroll.bounds, to: nil)
      let probeVis = try ctx.unwrap(E2EViewFrames.visibleFrame(p12Tag, in: w), "probe pill")
      let gProbe = await E2EDragGesture.begin(at: NSPoint(x: probeVis.midX, y: probeVis.midY), in: w)
      await gProbe.move(to: NSPoint(x: probeVis.midX + 14, y: probeVis.midY), duration: 0.1)
      try await ctx.waitUntil("N12b probe: favorites cell opened and shifted pills", timeout: 3) {
        frame("strip.favorites.cell") != nil && scroll.convert(scroll.bounds, to: nil).minX > pillsBeforeShift.minX + 60
      }
      let shiftX = scroll.convert(scroll.bounds, to: nil).minX - pillsBeforeShift.minX
      await gProbe.release()
      try await ctx.waitUntil("N12b probe: ended and pills returned", timeout: 3) {
        !stripDrag.showsDropAreas && abs(scroll.convert(scroll.bounds, to: nil).minX - pillsBeforeShift.minX) < 2
      }
      clip.scroll(to: NSPoint(x: p12View.frame.maxX - 26, y: clip.bounds.minY))
      scroll.reflectScrolledClipView(clip)
      try await ctx.waitUntilSteady("p12 scrolled", timeout: 3) { E2EViewFrames.visibleFrame(p12Tag, in: w) }
      // Find a visible pill inside the shifted footprint once `favoritesCell` opens (outside the unshifted footprint).
      let shiftedMinX = pillsBeforeShift.minX + shiftX + 8
      let shiftedMaxX = pillsBeforeShift.minX + shiftX + 44
      let shiftedPill = try ctx.unwrap(pages.first { tab in
        guard let r = E2EViewFrames.visibleFrame("strip.pill.\(tab.id.uuidString)", in: w) else { return false }
        return r.maxX > shiftedMinX + 6 && r.minX < shiftedMaxX - 6
      }, "N12b: visible pill in shifted footprint [\(shiftedMinX)...\(shiftedMaxX)]")
      let shiftedRect = try ctx.unwrap(E2EViewFrames.visibleFrame("strip.pill.\(shiftedPill.id.uuidString)", in: w), "shifted pill rect")
      let pressX = min(shiftedRect.maxX - 4, max(shiftedRect.minX + 4, pillsBeforeShift.minX + shiftX + 18))
      let pressShift = NSPoint(x: pressX, y: shiftedRect.midY)
      let gShift = await E2EDragGesture.begin(at: pressShift, in: w)
      // Lift purely vertically (keeping X stationary at `targetPressX` while `favoritesCell` shifts `pills` right).
      await gShift.move(to: NSPoint(x: pressShift.x, y: pressShift.y - 11), duration: 0.1)
      try await ctx.waitUntil("N12b: lifted and pills shifted under stationary hand", timeout: 3) {
        stripDrag.lifted?.entry.id == shiftedPill.id
          && scroll.convert(scroll.bounds, to: nil).minX > pillsBeforeShift.minX + 60
      }
      await ctx.sleep(0.35)
      ctx.expect(frame("strip.mainLabel.stuck") == nil && frame("strip.pin.stuck") == nil,
                 "N12b: sticky labels stay suppressed under stationary hand after empty-well shift")
      // Move away past the shifted footprint: sticky label appears now.
      await gShift.move(to: NSPoint(x: pressShift.x + 220, y: pressShift.y - 11), duration: 0.2)
      try await ctx.waitUntil("N12b: leaving shifted footprint reveals sticky Main label", timeout: 3) {
        frame("strip.mainLabel.stuck") != nil
      }
      await gShift.release()
      try await ctx.waitUntil("N12b: drag ended", timeout: 3) { !stripDrag.showsDropAreas }
    }

    // H1 in the top bar: dropping an untouched active New Page N with a background page B beside Side pill S preserves
    // both page identities in both pickup orders ([N, B] and [B, N]) with one Undo.
    s.test("sidebar at the top, grouped active New Page and background page beside Side preserves both (H1)",
           timeout: 60, requires: [.shellDriver, .fixtures]) { ctx in
      let t = try await self.topStrip(ctx, tree: [("A", []), ("B", []), ("S", [])], folder: [])
      let (app, w, ws) = (t.app, t.w, t.workspace)
      app.actions.removeFolder(t.folder)
      let a = try t.page("A")
      let b = try t.page("B")
      let s = try t.page("S")
      let stripDrag = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
      ctx.onCleanup {
        ws.liveState.selection = []
        for tab in ws.tabs {
          tab.attachedToID = nil
          if tab.parent != nil { app.actions.removeSubtab(tab, canUndo: false) }
          if tab.displayInSideView { app.actions.toggleTabInSideView(tab) }
        }
        app.rightPanel.showHover = false
        app.rightPanel.showing = false
        app.rightPanel.sideViewType = .home
      }

      app.actions.toggleTabInSideView(s)
      app.actions.setSecondary(s, in: ws)
      let n = try ctx.unwrap(app.actions.newPage(openCommandBar: false), "fresh New Page N")
      try ctx.require(n.isFreshNewPage && ws.primaryTab === n && ws.primaryTabs.map(\.id) == [n.id, a.id, b.id],
                      "H1 bar setup: N, A, B in Main with active fresh New Page N")
      app.rightPanel.showHover = false
      app.rightPanel.sideViewType = .sideWebView
      app.rightPanel.showing = false
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("H1 pills", timeout: 3) {
        [E2EViewFrames.visibleFrame("strip.pill.\(n.id.uuidString)", in: w),
         E2EViewFrames.visibleFrame("strip.pill.\(b.id.uuidString)", in: w)]
      }

      for (label, lifted) in [("lift N ([N, B])", n), ("lift B ([B, N])", b)] {
        ws.liveState.selection = [n, b]
        try await self.sidebarAtRest(ctx, in: w)
        try await ctx.waitUntilSteady("H1 bar \(label): lifted pill", timeout: 3) {
          E2EViewFrames.visibleFrame("strip.pill.\(lifted.id.uuidString)", in: w)
        }
        let changeBefore = app.undoChangeCount
        let liftPill = try ctx.unwrap(E2EViewFrames.visibleFrame("strip.pill.\(lifted.id.uuidString)", in: w),
                                      "H1 bar \(label): lifted pill")
        let start = NSPoint(x: liftPill.midX, y: liftPill.midY)
        let g = await E2EDragGesture.begin(at: start, in: w)
        await g.move(to: NSPoint(x: start.x + 14, y: start.y), duration: 0.08)
        try await ctx.waitUntil("H1 bar \(label): lifted with both N and B carried", timeout: 3) {
          stripDrag.lifted?.entry.id == lifted.id
            && stripDrag.carriedSession?.roots.map(\.id).contains(n.id) == true
            && stripDrag.carriedSession?.roots.map(\.id).contains(b.id) == true
        }
        // Let the 300ms pickup hold and strip layout shift (favorites cell + companion collapse) settle before reading S.
        await ctx.sleep(0.35)
        let sPill = try ctx.unwrap(E2EViewFrames.visibleFrame("strip.pill.\(s.id.uuidString)", in: w),
                                   "H1 bar \(label): Side pill S")
        let dropAt = NSPoint(x: sPill.maxX - 8, y: sPill.midY)
        await g.move(to: dropAt, duration: 0.025, hz: 20)
        try await ctx.waitUntil("H1 bar \(label): placement beside S ready", timeout: 3) {
          guard let carried = stripDrag.lifted else { return false }
          let row = SidebarStripRow.strip(for: ws, dragged: carried.dragged, session: stripDrag.carriedSession)
          guard let entry = row.entries.first(where: { $0.id == s.id }) else { return false }
          return stripDrag.target == .gap(entry.gapAfter) || stripDrag.target == .gap(entry.gapBefore)
        }
        await g.release()
        try await ctx.waitUntil("H1 bar \(label): both N and B survive in Side with Side open", timeout: 3) {
          !stripDrag.showsDropAreas
            && n.workspace === ws && !n.liveState.pendingDeletion && n.displayInSideView
            && b.workspace === ws && !b.liveState.pendingDeletion && b.displayInSideView
            && ws.primaryTab === a && ws.secondaryTab === n
            && app.rightPanel.showing && !app.rightPanel.showHover && app.rightPanel.sideViewType == .sideWebView
        }
        ctx.expectEqual(app.undoChangeCount, changeBefore + 1, "H1 bar \(label): one Undo step")
        app.undo()
        try await ctx.waitUntil("H1 bar \(label): Undo restores N and B to Main and closes Side", timeout: 3) {
          ws.primaryTabs.map(\.id) == [n.id, a.id, b.id]
            && !n.displayInSideView && !b.displayInSideView
            && ws.primaryTab === n && ws.secondaryTab === s
            && !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening
        }
        try await self.sidebarAtRest(ctx, in: w)
      }
    }

    // In the top bar: Main has fresh active New Page N, A, M (paired with P), and loose Side T.
    // Selecting N, lifting P from M's right half, and dropping level beside T preserves both P and N, keeps Side open,
    // and restores N in Main plus P's pair on M with one Undo.
    s.test("sidebar at the top, detached paired Side half with selected active New Page beside Side preserves both and restores pair on Undo (H1)",
           timeout: 60, requires: [.shellDriver, .fixtures]) { ctx in
      let setup = try await self.topStrip(ctx, tree: [("A", []), ("M", []), ("P", []), ("T", [])], folder: [])
      let (app, w, ws) = (setup.app, setup.w, setup.workspace)
      app.actions.removeFolder(setup.folder)
      let a = try setup.page("A")
      let m = try setup.page("M")
      let p = try setup.page("P")
      let t = try setup.page("T")
      let stripDrag = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
      ctx.onCleanup {
        ws.liveState.selection = []
        for tab in ws.tabs {
          tab.attachedToID = nil
          if tab.parent != nil { app.actions.removeSubtab(tab, canUndo: false) }
          if tab.displayInSideView { app.actions.toggleTabInSideView(tab) }
        }
        app.rightPanel.showHover = false
        app.rightPanel.showing = false
        app.rightPanel.sideViewType = .home
      }

      try await ctx.env.ensureForeground(w)
      app.actions.toggleTabInSideView(p)
      app.actions.toggleTabInSideView(t)
      try ctx.require(app.actions.attach(p, to: m), "H1 bar setup: pair P with M")
      let n = try ctx.unwrap(app.actions.newPage(openCommandBar: false), "fresh New Page N")
      app.actions.setSecondary(t, in: ws)
      try ctx.require(n.isFreshNewPage && ws.primaryTab === n && ws.primaryTabs.map(\.id) == [n.id, a.id, m.id]
                        && p.attachedToID == m.id && ws.secondaryTab === t,
                      "H1 bar setup: N, A, M(paired P) in Main; loose T in Side")
      app.rightPanel.showHover = false
      app.rightPanel.sideViewType = .sideWebView
      app.rightPanel.showing = false
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("paired pill M", timeout: 3) {
        E2EViewFrames.visibleFrame("strip.pill.\(m.id.uuidString)", in: w)
      }

      ws.liveState.selection = [n]
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("paired pill M selected", timeout: 3) {
        E2EViewFrames.visibleFrame("strip.pill.\(m.id.uuidString)", in: w)
      }
      let changeBefore = app.undoChangeCount
      let mPill = try ctx.unwrap(E2EViewFrames.visibleFrame("strip.pill.\(m.id.uuidString)", in: w), "paired pill M")
      // Grab the right half of M's pill to detach and carry P alongside selected N.
      let start = NSPoint(x: mPill.minX + mPill.width * 0.75, y: mPill.midY)
      let g = await E2EDragGesture.begin(at: start, in: w)
      await g.move(to: NSPoint(x: start.x + 14, y: start.y), duration: 0.08)
      try await ctx.waitUntil("H1 bar: paired half P lifted carrying [P, N]", timeout: 3) {
        stripDrag.lifted?.sideHalf == true
          && stripDrag.carriedSession?.draggingTab === p
          && stripDrag.carriedSession?.roots.map(\.id) == [p.id, n.id]
      }
      await ctx.sleep(0.35)
      let tPill = try ctx.unwrap(E2EViewFrames.visibleFrame("strip.pill.\(t.id.uuidString)", in: w), "Side pill T")
      await g.move(to: NSPoint(x: tPill.maxX - 8, y: tPill.midY), duration: 0.25)
      _ = await ctx.poll(timeout: 0.25) { stripDrag.slotAfter == t.id || stripDrag.slotBefore == t.id }
      await g.release()

      try await ctx.waitUntil("H1 bar: both P and N survive in Side with Side open", timeout: 3) {
        !stripDrag.showsDropAreas
          && p.workspace === ws && !p.liveState.pendingDeletion && p.displayInSideView && p.attachedToID == nil
          && n.workspace === ws && !n.liveState.pendingDeletion && n.displayInSideView
          && ws.primaryTab === a && ws.secondaryTab === n
          && app.rightPanel.showing && !app.rightPanel.showHover && app.rightPanel.sideViewType == .sideWebView
      }
      ctx.expectEqual(app.undoChangeCount, changeBefore + 1, "H1 bar: one Undo step")
      app.undo()
      try await ctx.waitUntil("H1 bar: Undo restores N in Main, P's pair on M, and closes Side", timeout: 3) {
        ws.primaryTabs.map(\.id) == [n.id, a.id, m.id]
          && !n.displayInSideView && n.workspace === ws && !n.liveState.pendingDeletion
          && p.displayInSideView && p.attachedToID == m.id
          && ws.primaryTab === n && ws.secondaryTab === t
          && !app.rightPanel.showing && !app.rightPanel.isShowingOrOpening
      }
    }

    s.test("sidebar at the top and bottom: equal gutters in all states and split icon",
           timeout: 90, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      try await ctx.env.ensureForeground(w)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let content = try ctx.unwrap(w.contentView, "window content")
      let savedLayout = E2ESidebarLayout(app.layout)
      let (savedFrame, savedPlacement, savedRow) = (w.frame, app.sidebarPlacement, app.preferences.enableWorkspaceRow)
      let download = app.downloads.start(AccountDataSuites.RunningDownload())
      ctx.onCleanup {
        download.state = .cancelled
        app.downloads.clearInactive()
        if app.rightPanel.isShowingOrOpening { app.toggleSplitScreen() }
        app.preferences.enableWorkspaceRow = savedRow
        app.workspaceRowSettingChanged()
        app.sidebarPlacement = savedPlacement
        w.setFrame(savedFrame, display: true)
        savedLayout.restore(app.layout)
      }
      if app.rightPanel.isShowingOrOpening { app.toggleSplitScreen() }
      app.preferences.enableWorkspaceRow = true
      app.workspaceRowSettingChanged()
      try await PixelScreen.moveToTwoX(w, ctx)
      let ids = try await ctx.workspace(d, "Strip gutters", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      await d.e2eSelectWorkspace(id: ids.ws)
      let mainBrowser = try await ctx.readyBrowser(d, w, try ctx.unwrap(ids["a"], "main page"))
      await E2EInput.hover(to: NSPoint(x: content.bounds.midX, y: 120), in: w)

      // The page's clip sits `cardOutlineInset` (1 pt) inside the page card's outer rect on every side.
      @MainActor func pageCard(_ browser: BrowserHandle) -> NSRect? {
        browser.view.superview.map { $0.convert($0.bounds, to: nil).insetBy(dx: -ShellGeometry.cardOutlineInset, dy: -ShellGeometry.cardOutlineInset) }
      }
      @MainActor func stripFrame() -> NSRect? { E2EViewFrames.frame("sidebar", in: w, pastLeftEdge: true) }
      @MainActor func splitSymbol() -> String? {
        (E2EViewFrames.tagged("topbar.splitScreen", in: w)?.view.superview as? TopBarButton)?.symbol
      }
      @MainActor func expectEqualGutters(_ label: String, atTop: Bool, shown: Bool, sideBrowser: BrowserHandle? = nil) {
        let width = content.bounds.width, height = content.bounds.height
        let expected = ShellGeometry.margin
        guard let main = pageCard(mainBrowser) else {
          ctx.expect(false, "\(label): main card frame found")
          return
        }
        let strip = shown ? stripFrame() : nil
        // AppKit y runs up: top of window is `height`, bottom is `0`.
        let topGutter = (atTop && shown ? (strip?.minY ?? height) : height) - main.maxY
        let bottomGutter = main.minY - (!atTop && shown ? (strip?.maxY ?? 0) : 0)
        let leftGutter = main.minX
        let rightEdge = sideBrowser.flatMap(pageCard)?.maxX ?? main.maxX
        let rightGutter = width - rightEdge
        let desc = String(format: "L=%.1f R=%.1f T=%.1f B=%.1f (expected %.1f)", leftGutter, rightGutter, topGutter, bottomGutter, expected)
        ctx.expect(abs(leftGutter - expected) <= 1.0 && abs(rightGutter - expected) <= 1.0
                     && abs(topGutter - expected) <= 1.0 && abs(bottomGutter - expected) <= 1.0,
                   "\(label): equal gutters on all four sides", desc)
        if let sideBrowser, let side = pageCard(sideBrowser) {
          let midGutter = side.minX - main.maxX
          ctx.expect(abs(side.minY - main.minY) <= 1.0 && abs(side.maxY - main.maxY) <= 1.0
                       && abs(midGutter - ShellGeometry.handleColumn) <= 1.0,
                     "\(label): side card shares vertical gutters and keeps equal middle gutter",
                     "main \(NSStringFromRect(main)), side \(NSStringFromRect(side))")
        }
      }

      // Top placement: shown, then hidden (collapsed), with and without Side page.
      app.setLeftPanel(showing: true, floating: false)
      app.sidebarPlacement = .top
      try await ctx.waitUntil("top strip docked", timeout: 3) {
        guard let f = stripFrame() else { return false }
        return abs(f.maxY - content.bounds.height) <= 1.5 && abs(f.height - ShellGeometry.stripHeight) <= 1.5
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("top shown card", timeout: 3) { pageCard(mainBrowser) }
      try await ctx.waitUntil("packed strip shows downloads", timeout: 3) {
        E2EViewFrames.frame("topbar.downloads", in: w) != nil
      }
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "c14-top-strip-downloads-divider")
      if let focus = E2EViewFrames.frame("topbar.focusMode", in: w),
         let dl = E2EViewFrames.frame("topbar.downloads", in: w),
         let split = E2EViewFrames.frame("topbar.splitScreen", in: w) {
        // The strip's buttons keep the top bar's plate gap; Downloads' 1 pt hairline sits in the gap after it.
        let gap = Metrics.topBarPlateGap
        ctx.expect(abs(dl.minX - focus.maxX - gap) <= 0.5, "strip: Focus and Downloads keep the plate gap",
                   String(format: "gap %.1f pt, expected %.1f", dl.minX - focus.maxX, gap))
        ctx.expect(abs(split.minX - dl.maxX - gap) <= 0.5, "strip: Downloads keeps the plate gap before Side Page, its hairline in it",
                   String(format: "gap %.1f pt, expected %.1f", split.minX - dl.maxX, gap))
        let dlButton = E2EViewFrames.tagged("topbar.downloads", in: w)?.view.superview
        let divider = (dlButton?.superview as? ButtonCluster).flatMap { cluster in
          Mirror(reflecting: cluster).children.first { $0.label == "downloadsDivider" }?.value as? CALayer
        }
        ctx.expect(divider.map { !$0.isHidden && abs($0.frame.width - 1) <= 0.5 } ?? false,
                   "packed strip: Downloads separator layer is visible and 1 pt wide")
      } else {
        ctx.expect(false, "packed strip: focusMode, downloads, and splitScreen frames found")
      }
      download.state = .cancelled
      app.downloads.clearInactive()
      try await ctx.waitUntil("downloads cleared from strip", timeout: 3) {
        E2EViewFrames.frame("topbar.downloads", in: w) == nil
      }
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "c-top-strip-shown")
      ctx.expectEqual(splitSymbol(), BarButtons.panelSymbol(app.rightPanel.showing), "top strip: Side Page shows the right panel's icon, as the top bar's does")
      expectEqualGutters("top shown", atTop: true, shown: true)

      withAppAnimation(nil) { app.layout.toggleLeftPanel(focusMode: false) }
      try await ctx.waitUntil("top strip hidden", timeout: 3) {
        !app.layout.showLeftPanel && (stripFrame().map { $0.minY >= content.bounds.height } ?? true)
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("top hidden card", timeout: 3) { pageCard(mainBrowser) }
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "c-top-strip-hidden")
      expectEqualGutters("top hidden", atTop: true, shown: false)

      // Side page open in top placement (hidden and shown).
      let side = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/nav/c.html"), switchToTab: true,
                                                       displayInSideView: true), "side page")
      try await ctx.waitUntil("side page loaded", timeout: 10) {
        guard let b = d.e2eBrowser(tabID: side.id.uuidString) else { return false }
        return app.rightPanel.showing && b.view.window === w && !b.state.isLoading && b.state.url != nil
      }
      let sideBrowser = try ctx.unwrap(d.e2eBrowser(tabID: side.id.uuidString), "side browser")
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("top hidden + side cards", timeout: 3) { [pageCard(mainBrowser), pageCard(sideBrowser)] }
      expectEqualGutters("top hidden + side", atTop: true, shown: false, sideBrowser: sideBrowser)
      app.setLeftPanel(showing: true, floating: false)
      try await ctx.waitUntil("top strip docked with side page", timeout: 3) {
        stripFrame().map { abs($0.maxY - content.bounds.height) <= 1.5 } ?? false
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("top shown + side cards", timeout: 3) { [pageCard(mainBrowser), pageCard(sideBrowser)] }
      expectEqualGutters("top shown + side", atTop: true, shown: true, sideBrowser: sideBrowser)

      // Bottom placement: shown (with and without Side page), then hidden.
      app.toggleSplitScreen()
      try await ctx.waitUntil("side page closed", timeout: 5) { !app.rightPanel.showing }
      app.sidebarPlacement = .bottom
      try await ctx.waitUntil("bottom strip docked", timeout: 3) {
        stripFrame().map { abs($0.minY) <= 1.5 && abs($0.height - ShellGeometry.stripHeight) <= 1.5 } ?? false
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("bottom shown card", timeout: 3) { pageCard(mainBrowser) }
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "c-bottom-strip-shown")
      ctx.expectEqual(splitSymbol(), BarButtons.panelSymbol(app.rightPanel.showing), "bottom strip: Side Page shows the right panel's icon, as the top bar's does")
      expectEqualGutters("bottom shown", atTop: false, shown: true)

      app.setLeftPanel(showing: false, floating: true)
      try await ctx.waitUntil("bottom strip hidden", timeout: 3) {
        !app.layout.showLeftPanel && (stripFrame().map { $0.maxY <= 0 } ?? true)
      }
      try await self.sidebarAtRest(ctx, in: w)
      try await ctx.waitUntilSteady("bottom hidden card", timeout: 3) { pageCard(mainBrowser) }
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "c-bottom-strip-hidden")
      expectEqualGutters("bottom hidden", atTop: false, shown: false)
    }
  }
}

private final class StripTestDraggingInfo: NSObject, NSDraggingInfo {
  private let window: NSWindow
  private let location: NSPoint
  private let pasteboard: NSPasteboard

  init(window: NSWindow, location: NSPoint, pasteboard: NSPasteboard) {
    self.window = window
    self.location = location
    self.pasteboard = pasteboard
  }

  var draggingDestinationWindow: NSWindow? { window }
  var draggingSourceOperationMask: NSDragOperation { .copy }
  var draggingLocation: NSPoint { location }
  var draggedImageLocation: NSPoint { location }
  var draggedImage: NSImage? { nil }
  var draggingPasteboard: NSPasteboard { pasteboard }
  var draggingSource: Any? { nil }
  var draggingSequenceNumber: Int { 1 }
  var draggingFormation: NSDraggingFormation { get { .default } set {} }
  var animatesToDestination: Bool { get { false } set {} }
  var numberOfValidItemsForDrop: Int { get { 1 } set {} }
  var springLoadingHighlight: NSSpringLoadingHighlight { .none }
  func slideDraggedImage(to screenPoint: NSPoint) {}
  func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?,
                              classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                              using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
  func resetSpringLoading() {}
}
