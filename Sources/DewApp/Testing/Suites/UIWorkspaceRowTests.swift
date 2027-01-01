#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Settings › Advanced › Experimental › "Classic sidebar" off (`WorkspaceRowController`): no workspace
/// column; the workspaces are in a picker the box at the bottom left opens above itself, and the bottom bar shows
/// them, or those around the current one when they don't all fit. The title only names the workspace, but opens the
/// row under itself while that box is hidden (`workspaceTitleOpensRow`). A click on a tile goes there; the title's ⋯
/// edits the workspace without the row ever opening, and lists its extensions as tiles; ⌘ held opens it (a hidden
/// sidebar slides in first) and a ⌘-click is no hold; a page dragged onto the box opens it and drops on a workspace;
/// two fingers sideways on the sidebar switch one workspace over, round and round (`WorkspaceRing`).
extension UISuites {
  func addWorkspaceRowTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .fixtures]

    s.test("workspace row: the title only names the workspace; with the bottom left box hidden, hover shows its chevron without opening, clicking opens the row, a tile switches, ⋯ edits",
           requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      let home = try await ctx.workspace(d, "Row home", tree: [("r1", [])])
      let away = try awayFromSidebar(ctx, w)
      // With the box there, the title is a name: no chevron on hover, and a click opens nothing.
      let named = try await ctx.visibleControl("workspaceRow.toggle", in: w, "the title")
      await E2EInput.hover(to: NSPoint(x: named.midX, y: named.midY), in: w)
      _ = await ctx.poll(timeout: 0.6) { E2EViewFrames.frame("workspaceRow.chevron", in: w) != nil }
      ctx.expect(E2EViewFrames.frame("workspaceRow.chevron", in: w) == nil, "no chevron on the title while the box opens the workspaces")
      await E2EInput.click(at: NSPoint(x: named.midX, y: named.midY), in: w)
      _ = await ctx.poll(timeout: 0.4) { row.isVisible }
      ctx.expect(!row.isVisible, "a click on the title opens nothing")
      try await workspaceTitleOpensRow(ctx, app)
      await E2EInput.hover(to: away, in: w)
      try await ctx.waitUntil("off the title", timeout: 2) {
        E2EViewFrames.frame("workspaceRow.chevron", in: w) == nil && !row.isVisible
      }
      try await self.sidebarAtRest(ctx, "title at rest", in: w)
      ctx.expect(E2EViewFrames.frame("workspaceRow.toggle", in: w) != nil, "the title has the workspaces button")
      ctx.expect(E2EViewFrames.frame("workspaceRow.chevron", in: w) == nil, "no chevron off the title")
      ctx.expect(!row.isVisible, "closed at rest")

      // Hovering the workspace title swaps the workspace icon in-place with a downward chevron and does NOT auto-open the row.
      let button = try await ctx.visibleControl("workspaceRow.toggle", in: w, "the title's workspaces button")
      let titleTextBefore = try ctx.unwrap(E2EViewFrames.frame("workspaceRow.titleText", in: w), "the workspace title text at rest")
      let iconBoxBefore = try ctx.unwrap(E2EViewFrames.frame("workspaceRow.icon", in: w), "the workspace icon at rest")
      // Design rule S6: one line through the middle of the name's capitals cuts through the middle of the icon's ink, and
      // of the chevron's in its place (a name most often starts with a capital, so the row keeps to its capitals). Measured on the window's own picture: by their
      // boxes the icon sat 2.75 pt high and the chevron 3 pt.
      // `area`: where only its ink is (window points, up).
      @MainActor func onNamesLine(_ area: NSRect, _ what: String) throws {
        // Still at 2x and shown (below): a window put back on a 1x screen, or held hidden while it moves, reads 1x or blank.
        if w.backingScaleFactor < 2 || E2EBackground.isHeldHidden(w) {
          try ctx.envBlocked("the window isn't at 2x and shown for \(what)'s ink reading: \(PixelScreen.describe(w))")
        }
        let picture = try ctx.unwrap(E2ECapture.windowImage(w), "a capture of the window")
        let scale = CGFloat(picture.width) / w.frame.width
        func top(_ r: NSRect) -> CGRect { CGRect(x: r.minX, y: w.frame.height - r.maxY, width: r.width, height: r.height) }
        let text = top(try ctx.unwrap(E2EViewFrames.frame("workspaceRow.titleText", in: w), "the workspace title text"))
        let background = try ctx.unwrap(E2ECapture.pixel(picture, atTopLeftPoint: CGPoint(x: text.maxX + 3, y: text.midY), scale: scale),
                                         "the title after the name")
        let markRows = try ctx.unwrap(Self.inkRows(picture, area: top(area), scale: scale, background: background),
                                      "\(what)'s ink")
        let nameRows = try ctx.unwrap(Self.inkRows(picture, area: text, scale: scale, background: background), "the name's ink")
        // The name's middle line: half its font's cap height above its baseline, the bottom of its ink (the test
        // workspaces' names have no descenders).
        let markMiddle = Self.middle(of: markRows)
        let nameMiddle = (nameRows.max() ?? 0) + 0.5 / scale - WorkspaceRowTitle.nameFont.capHeight / 2
        ctx.expect(abs(markMiddle - nameMiddle) <= 1, "one line cuts through the middle of \(what) and the name",
                   "\(what)'s ink middle \(markMiddle) pt, the name's capitals' middle \(nameMiddle) pt (from the window's top)")
      }
      // Read at 2x: at 1x each ink row is a whole point, and the faint row under the name's baseline (its random number's
      // digits decide how faint) counts or not from one run to the next, a point either way. On a 2x screen (a Retina
      // Mac's own, or a test Mac's 2x one) for the two readings, then back where it was.
      let homeFrame = w.frame
      if w.backingScaleFactor < 2 {
        guard let retina = NSScreen.screens.first(where: { $0.backingScaleFactor >= 2 }) else {
          try ctx.envBlocked("no 2x screen for design rule S6's ink readings")
        }
        ctx.onCleanup { if w.frame != homeFrame { w.setFrame(homeFrame, display: true) } }
        let area = retina.visibleFrame
        w.setFrameOrigin(NSPoint(x: area.minX + 8, y: area.maxY - w.frame.height - 8))
        try await ctx.waitUntil("the window on the 2x screen", timeout: 5) { w.backingScaleFactor >= 2 && !E2EBackground.isHeldHidden(w) }
        try await self.sidebarAtRest(ctx, "title at rest at 2x", in: w)
      }
      // The icon's slot less its sides: the glyph's middle, never the unread dot past its corner.
      try onNamesLine(iconBoxBefore.insetBy(dx: 5, dy: 0), "the icon")
      await E2EInput.hover(to: NSPoint(x: button.midX, y: button.midY), in: w)
      try await ctx.waitUntil("hovering the title swaps the icon with the downward chevron", timeout: 1.5) {
        E2EViewFrames.frame("workspaceRow.chevron", in: w) != nil
      }
      _ = await ctx.poll(timeout: 0.6) { row.isVisible || row.bubbleRaised }
      ctx.expect(!row.isVisible, "hovering the workspace title does not auto-open the row")
      ctx.expect(!row.bubbleRaised, "hovering does not raise the drip circle")
      let chevron = try ctx.unwrap(E2EViewFrames.frame("workspaceRow.chevron", in: w), "the hover chevron")
      let iconBox = try ctx.unwrap(E2EViewFrames.frame("workspaceRow.icon", in: w), "the workspace icon")
      let titleText = try ctx.unwrap(E2EViewFrames.frame("workspaceRow.titleText", in: w), "the workspace title text")
      let moreOnHover = try ctx.unwrap(E2EViewFrames.frame("workspaceRow.settings", in: w), "the hover ⋯")
      // The chevron is a bitmap on whole device pixels (`SymbolImages.Rendered.origin`): within half a pixel of the
      // icon's middle (on a 1x screen an even-width chevron over an odd-width icon is half a point off).
      ctx.expect(abs(chevron.midX - iconBox.midX) <= 0.5 / w.backingScaleFactor + 0.01, "the chevron replaces the workspace icon in-place",
                 "chevron=\(chevron) icon=\(iconBox)")
      ctx.expect(abs(titleText.minX - titleTextBefore.minX) < 0.5 && abs(iconBox.minX - iconBoxBefore.minX) < 0.5,
                 "hovering causes zero horizontal movement of the icon or title text")
      ctx.expect(abs(iconBox.midY - titleText.midY) < 0.5 && abs(titleText.midY - moreOnHover.midY) < 0.5,
                 "icon slot, title text and ⋯ share one horizontal centerline",
                 "icon=\(iconBox.midY) text=\(titleText.midY) more=\(moreOnHover.midY)")
      try onNamesLine(chevron, "the chevron")
      _ = ctx.capture(w, "workspace-row-title-hover")
      if w.frame != homeFrame {
        w.setFrame(homeFrame, display: true)
        try await ctx.waitUntil("the window back where it was", timeout: 5) { w.frame == homeFrame }
        try await self.sidebarAtRest(ctx, "title back where it was", in: w)
      }

      // Clicking the chevron/title opens and pins the row, and switches the chevron back to the workspace icon.
      await E2EInput.click(at: NSPoint(x: chevron.midX, y: chevron.midY), in: w)
      try await ctx.waitUntil("clicking the chevron opens the row", timeout: 2) { row.isInteractive && row.isPinned }
      try await ctx.waitUntil("once clicked open, the chevron switches back to the workspace icon", timeout: 1.5) {
        E2EViewFrames.frame("workspaceRow.chevron", in: w) == nil
      }
      _ = ctx.capture(w, "workspace-row-open")
      ctx.expectEqual((row.glyphAnchor as? WorkspaceRowTitle.Bubble)?.lightDropForTesting, 0,
                      "the circle raised behind the icon has its light along its top (design rule G2)")
      let target: Workspace = try ctx.unwrap(app.library.visibleWorkspaces.first { (ws: Workspace) in
        ws.id.uuidString != home.ws && rowTile(d, ws.id.uuidString) != nil
      }, "another workspace's tile in view")
      let tile = try ctx.unwrap(rowTile(d, target.id.uuidString), "its tile")
      await E2EInput.hover(to: NSPoint(x: tile.midX, y: tile.midY), in: w)
      await E2EInput.click(at: NSPoint(x: tile.midX, y: tile.midY), in: w)
      try await ctx.waitUntil("a tile click goes there and the row closes", timeout: 2) {
        app.currentWorkspace === target && !row.isVisible
      }

      await d.e2eSelectWorkspace(id: home.ws)
      try await ctx.waitUntil("back home", timeout: 3) { d.e2eCurrentWorkspaceID() == home.ws }
      await E2EInput.hover(to: away, in: w)
      try await ctx.waitUntil("off the title after returning home", timeout: 2) {
        E2EViewFrames.frame("workspaceRow.settings", in: w) == nil
      }
      try await self.sidebarAtRest(ctx, "back home at rest", in: w)

      // The ⋯ shows while the title is hovered (its end, past the workspaces button) and edits; the row never opens on
      // the way.
      let title = try ctx.unwrap(E2EViewFrames.frame("sidebar.workspaceTitle", in: w), "the title")
      ctx.expect(E2EViewFrames.frame("workspaceRow.settings", in: w) == nil, "no ⋯ (nor room kept for it) off the title")
      await E2EInput.hover(to: NSPoint(x: title.maxX - 2, y: title.midY), in: w)
      try await ctx.waitUntil("the ⋯ shows on the hovered title", timeout: 1) { E2EViewFrames.frame("workspaceRow.settings", in: w) != nil }
      try await self.sidebarAtRest(ctx, "⋯ settled", in: w)
      let more = try ctx.unwrap(E2EViewFrames.frame("workspaceRow.settings", in: w), "the title's ⋯")
      ctx.expect(more.maxX <= title.maxX + 0.5 && more.minX > title.midX, "the ⋯ at the title's end")
      var opened = false
      await E2EInput.hover(to: NSPoint(x: more.midX, y: more.midY), in: w)
      _ = await ctx.poll(timeout: 0.35, interval: 0.02) {
        if row.isVisible { opened = true }
        return row.isVisible || row.bubbleRaised
      }
      ctx.expect(!row.bubbleRaised, "the ⋯ doesn't raise the icon")
      await E2EInput.click(at: NSPoint(x: more.midX, y: more.midY), in: w)
      try await ctx.waitUntil("the ⋯ opens the workspace's settings", timeout: 2) {
        if row.isVisible { opened = true }
        return app.currentWorkspace?.liveState.editingAttribute != nil
      }
      ctx.expect(row.glyphAnchor?.subviews.first?.layer?.opacity == 0, "the icon's circle is down while editing")
      _ = await ctx.poll(timeout: 0.6, interval: 0.02) {
        if row.isVisible { opened = true }
        return opened
      }
      ctx.expect(!opened && !row.isVisible, "the row never opened on the way to editing, nor while editing")
      await E2EInput.press(.escape, in: w)
      _ = await ctx.poll(timeout: 0.5) { app.currentWorkspace?.liveState.editingAttribute == nil }
      if app.currentWorkspace?.liveState.editingAttribute != nil { await E2EInput.click(at: away, in: w) }
      try await ctx.waitUntil("the settings close", timeout: 2) { app.currentWorkspace?.liveState.editingAttribute == nil }
      await E2EInput.hover(to: away, in: w)
      try await ctx.waitUntil("nothing out", timeout: 2) { !row.isVisible }
      try await self.sidebarAtRest(ctx, "settings closed", in: w)

      // Opening the row by click, then clicking ⋯ opens the settings and closes the row.
      let button2 = try await ctx.visibleControl("workspaceRow.toggle", in: w, "the title's button again")
      let onName2 = NSPoint(x: button2.minX + 40, y: button2.midY)
      await E2EInput.hover(to: onName2, in: w)
      await E2EInput.click(at: onName2, in: w)
      try await ctx.waitUntil("clicking the name opens the row", timeout: 2) { row.isInteractive }
      try await ctx.waitUntil("the ⋯ is shown while hovering the title", timeout: 1) {
        E2EViewFrames.frame("workspaceRow.settings", in: w) != nil
      }
      let more2 = try ctx.unwrap(E2EViewFrames.frame("workspaceRow.settings", in: w), "the ⋯ with the row out")
      await E2EInput.hover(to: NSPoint(x: more2.midX, y: more2.midY), in: w)
      try await self.sidebarAtRest(ctx, "⋯ hovered with row out", in: w)
      await E2EInput.click(at: NSPoint(x: more2.midX, y: more2.midY), in: w)
      try await ctx.waitUntil("the ⋯ opens the settings with the row out", timeout: 2) {
        app.currentWorkspace?.liveState.editingAttribute != nil && windowShowing("workspaceSettings.icon") != nil
      }
      _ = await ctx.poll(timeout: 0.6) {
        app.currentWorkspace?.liveState.editingAttribute == nil || windowShowing("workspaceSettings.icon") == nil
      }
      ctx.expect(app.currentWorkspace?.liveState.editingAttribute != nil && windowShowing("workspaceSettings.icon") != nil,
                 "the settings stay open")
      ctx.expect(!row.isVisible, "the row went")
      await E2EInput.press(.escape, in: w)
      _ = await ctx.poll(timeout: 0.5) { app.currentWorkspace?.liveState.editingAttribute == nil }
      if app.currentWorkspace?.liveState.editingAttribute != nil { await E2EInput.click(at: away, in: w) }
      try await ctx.waitUntil("the settings close again", timeout: 2) { app.currentWorkspace?.liveState.editingAttribute == nil }

      // Pinned open by click: stays when pointer leaves, Esc closes it.
      await E2EInput.hover(to: away, in: w)
      try await self.sidebarAtRest(ctx, "away before pin", in: w)
      let button3 = try await ctx.visibleControl("workspaceRow.toggle", in: w, "the title's button")
      await E2EInput.click(at: NSPoint(x: button3.midX, y: button3.midY), in: w)
      try await ctx.waitUntil("clicking pins the row", timeout: 2) { row.isInteractive && row.isPinned }
      await E2EInput.hover(to: away, in: w)
      _ = await ctx.poll(timeout: 0.6) { !row.isVisible }
      ctx.expect(row.isVisible, "pinned, it stays when the pointer leaves")
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Esc closes it", timeout: 2) { !row.isVisible }
    }

    // ⌘ held on after a ⌘ shortcut Dew takes isn't a hold: ⌘← hides the sidebar and it stays hidden. Dew's key monitor
    // takes the keys it runs, and AppKit calls local monitors in no set order (it varies from launch to launch), so the
    // hold's own monitor sees ⌘← only some of the time: here never, as ⌘← goes straight to the key pipeline while ⌘ goes
    // through the app as a keyboard's would. Only the pipeline's word (`modifiersMadeAChord`) stops the hold. Let go and
    // held afresh, ⌘ opens the row as before.
    s.test("workspace row: ⌘ kept down after ⌘← opens nothing; ⌘ held afresh opens it", requires: shell) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let layout = app.layout
      let mode = system.env.shortcuts.mappingMode
      ctx.onCleanup {
        E2EInput.modifierTransitions(.command, down: false, in: w)
        system.env.setMappingMode(mode)
      }
      system.env.setMappingMode(.modern)
      let away = try awayFromSidebar(ctx, w)
      await E2EInput.hover(to: away, in: w)
      try await self.sidebarAtRest(ctx, "away before command", in: w)

      E2EInput.modifierTransitions(.command, down: true, in: w)
      await ctx.sleep(0.12)  // brief ⌘ hold before pressing ← (short of the 0.8 s hold timer).
      let snapshot = system.resolver.snapshot(for: w)
      let keyDown = try ctx.unwrap(E2EInput.keyEvent(.keyDown, key: .leftArrow, modifiers: .command, in: w), "⌘← down")
      ctx.expectEqual(system.pipeline.handleKeyDown(KeyEvent(keyDown), snapshot: snapshot), .consume, "Dew takes ⌘←")
      let keyUp = try ctx.unwrap(E2EInput.keyEvent(.keyUp, key: .leftArrow, modifiers: .command, in: w), "⌘← up")
      _ = system.pipeline.handleKeyUp(KeyEvent(keyUp), snapshot: snapshot)
      try await ctx.waitUntil("⌘←: the sidebar hidden", timeout: 2) { !layout.showLeftPanel }
      // Past the hold's 0.8 s from ⌘ going down, and the slide it would start; a frame every ~0.3 s for the brief.
      var cameBack = false
      _ = ctx.capture(w, "workspace-row-command-after-shortcut-00")
      for step in 1...5 where !cameBack {
        if await ctx.poll(timeout: 0.3, interval: 0.03, {
          layout.showLeftPanel || row.isVisible || app.sidebar.showWorkspaceNumbers
        }) {
          cameBack = true
        }
        _ = ctx.capture(w, String(format: "workspace-row-command-after-shortcut-%02d", step == 5 ? 49 : step * 10))
      }
      ctx.expect(!cameBack, "⌘ kept down after ⌘←: no sidebar, row or numbers")
      E2EInput.modifierTransitions(.command, down: false, in: w)
      try await self.sidebarAtRest(ctx, "command released", in: w)

      // A fresh hold: the hidden sidebar slides in and the row opens; let go, both go.
      E2EInput.modifierTransitions(.command, down: true, in: w)
      try await ctx.waitUntil("⌘ held afresh: the sidebar slides in and the row opens", timeout: 3) {
        layout.showLeftPanel && row.isInteractive && app.sidebar.showWorkspaceNumbers
      }
      E2EInput.modifierTransitions(.command, down: false, in: w)
      try await ctx.waitUntil("let go: both go", timeout: 2) { !layout.showLeftPanel && !row.isVisible }
    }

    s.test("workspace row: ⌘ held opens it with numbers, a hidden sidebar slides in first; a ⌘-click is no hold",
           requires: shell) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      let layout = app.layout
      ctx.onCleanup { E2EInput.modifierTransitions(.command, down: false, in: w) }
      let away = try awayFromSidebar(ctx, w)
      await E2EInput.hover(to: away, in: w)
      try await self.sidebarAtRest(ctx, "away before command hold", in: w)

      // Docked.
      E2EInput.modifierTransitions(.command, down: true, in: w)
      var numbersEarly = false
      try await ctx.waitUntil("⌘ held: the row opens with numbers", timeout: 3) {
        // Numbers show on the tiles only once the row is open and still (`isSettledIdle`).
        if row.isSettledIdle, !row.isInteractive { numbersEarly = true }
        return row.isSettledIdle && app.sidebar.showWorkspaceNumbers
      }
      ctx.expect(!numbersEarly, "no numbers before the row is open")
      _ = ctx.capture(w, "workspace-row-command")
      E2EInput.modifierTransitions(.command, down: false, in: w)
      try await ctx.waitUntil("let go: the row and numbers go", timeout: 2) { !row.isVisible && !app.sidebar.showWorkspaceNumbers }

      // Hidden: the sidebar slides in, then the row; letting go hides both.
      app.setLeftPanel(showing: false, floating: true)
      try await ctx.waitUntil("sidebar hidden", timeout: 2) { !layout.showLeftPanel }
      try await self.windowAtRest(ctx, "sidebar hidden settled", in: w)
      await E2EInput.hover(to: away, in: w)
      E2EInput.modifierTransitions(.command, down: true, in: w)
      try await ctx.waitUntil("hidden: the sidebar slides in and the row opens", timeout: 3) { layout.showLeftPanel && row.isInteractive }
      _ = ctx.capture(w, "workspace-row-command-hidden")
      E2EInput.modifierTransitions(.command, down: false, in: w)
      try await ctx.waitUntil("let go: both go", timeout: 2) { !layout.showLeftPanel && !row.isVisible }

      // A ⌘-click: no hold.
      app.setLeftPanel(showing: true, floating: false)
      try await ctx.waitUntil("sidebar docked", timeout: 2) { layout.showLeftPanel && !layout.leftPanelFloatingEnabled }
      try await self.windowAtRest(ctx, "sidebar docked settled", in: w)
      E2EInput.modifierTransitions(.command, down: true, in: w)
      await ctx.sleep(0.2)  // ⌘ held briefly before clicking to form a ⌘-click.
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        if let e = E2EInput.mouseEvent(type, at: away, in: w, modifiers: .command, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) {
          E2EInput.dispatch(e, via: nil)
        }
      }
      _ = await ctx.poll(timeout: 1.2) { row.isVisible || app.sidebar.showWorkspaceNumbers }
      ctx.expect(!row.isVisible && !app.sidebar.showWorkspaceNumbers, "⌘ held through a ⌘-click opens nothing")
      E2EInput.modifierTransitions(.command, down: false, in: w)
    }

    // report (30 Nov): the sidebar's edge dragged shut, its parts (the row's corner buttons at the bottom, the
    // favorites, the title) kept their sizes and showed past the narrow column over the page, down to the window's edge.
    // Past the column's edge only the page shows: the window's pixels there match the page's further along the same line.
    s.test("workspace row: the sidebar dragged narrower than its narrowest shows nothing past its edge, its corner buttons too",
           requires: shell.union([.captures])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      ctx.onCleanup { app.sidebar.liveResizeWidth = nil }
      // A plain page: a yellow band at its top, white under it, one line of text.
      let tree = try await ctx.workspace(d, "Narrow sidebar", tree: [("narrow", [])], urls: [try ctx.fixture("/theme/none.html")])
      await d.e2eSelectTab(id: tree["narrow"])
      let browser = try await ctx.readyBrowser(d, w, tree["narrow"])
      let content = try ctx.unwrap(w.contentView, "content view")
      let placement = app.sidebarPlacement
      ctx.onCleanup { app.sidebarPlacement = placement }
      // On either side: the edge facing the page is the right one, or the left with the sidebar on the right.
      for side in [SidebarPlacement.left, .right] {
        app.sidebarPlacement = side
        // `in` pt in from the column's edge, over the page (window coordinates).
        func page(_ inward: CGFloat, _ width: CGFloat) -> CGFloat {
          side == .left ? width + inward : content.bounds.maxX - width - inward
        }
        for width: CGFloat in [20, 0] {
          let prevW = browser.view.bounds.width
          app.sidebar.liveResizeWidth = width
          // As the edge's drag sets it (no animation); wait for the shell and page to lay out at the new width.
          _ = await ctx.poll(timeout: 2, interval: 0.02) {
            let bw = browser.view.bounds.width
            guard abs(bw - prevW) > 1 else { return false }
            return (try? await ctx.js(browser, "Math.abs(window.innerWidth - \(Int(bw.rounded()))) <= 2")) == .bool(true)
          }
          try await self.windowAtRest(ctx, "sidebar live-resized to \(Int(width))", in: w)
          let name = "sidebar-dragged-\(side.rawValue)-\(Int(width))"
          let image = try ctx.unwrap(ctx.capture(w, name), "capture \(name)")
          var stuck: [String] = []
          @MainActor func dark(_ x: CGFloat, _ y: CGFloat) -> Bool {
            guard let c = WindowCapture.pixel(image, in: w, at: NSPoint(x: x, y: y)) else { return false }
            return max(c.redComponent, c.greenComponent, c.blueComponent) < 0.5
          }
          // Bottom-left coordinates: from the corner buttons' line (8 pt up, 35 tall) to under the top bar (its
          // stoplights and buttons), every 10 pt, past the page's line of text (its row, a few words in from its left).
          for y in stride(from: CGFloat(25), through: content.bounds.maxY - 60, by: 10) {
            if stride(from: CGFloat(80), through: 480, by: 3).contains(where: { dark(page($0, width), y) }) { continue }
            guard let ref = WindowCapture.pixel(image, in: w, at: NSPoint(x: page(600, width), y: y)) else { continue }
            for inward in stride(from: CGFloat(4), through: 60, by: 4) {
              let x = page(inward, width)
              guard let here = WindowCapture.pixel(image, in: w, at: NSPoint(x: x, y: y)) else { continue }
              let apart = max(abs(here.redComponent - ref.redComponent), abs(here.greenComponent - ref.greenComponent),
                              abs(here.blueComponent - ref.blueComponent))
              if apart > 0.08 { stuck.append("(\(Int(x)), \(Int(y)))") }
            }
          }
          ctx.expect(stuck.isEmpty, "\(side.rawValue), at \(Int(width)) pt: nothing of the sidebar shows past its edge",
                     "\(stuck.count) points differ from the page: \(stuck.prefix(10).joined(separator: " "))")
        }
        app.sidebar.liveResizeWidth = nil
        _ = await ctx.poll(timeout: 2, interval: 0.02) { browser.view.bounds.width < content.bounds.width - 100 }
      }
    }

    s.test("workspace row: a page held on the box at the bottom left opens the picker and drops on another workspace's tile", requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      let dst = try await ctx.workspace(d, "Row drop target", tree: [("d1", [])])
      let src = try await ctx.workspace(d, "Row drag source", tree: [("dragme", []), ("stay", [])])
      let page = try ctx.unwrap(src["dragme"], "the page")
      // A table can report row rectangles before its cells are drawn.
      // A person cannot grab that row yet. Wait for and draw the real native cell before posting mouse-down.
      try await ctx.waitUntil("the drag source is mounted", timeout: 3) {
        guard let list = app.dragController.tabList, let id = UUID(uuidString: page),
              let i = list.rowIndex(ofTab: id), let (table, r) = list.place(ofRow: i),
              let cell = table.view(atColumn: 0, row: r, makeIfNecessary: true), cell.window === w else { return false }
        cell.layoutSubtreeIfNeeded()
        cell.displayIfNeeded()
        return !cell.bounds.isEmpty
      }
      w.contentView?.layoutSubtreeIfNeeded()
      w.displayIfNeeded()
      try await self.sidebarAtRest(ctx, "drag source settled", in: w)
      let from = try ctx.unwrap(await ctx.rowFrame(d, page), "its row")
      let icon = try await ctx.visibleControl("sidebar.allWorkspaces", in: w, "the box")
      let start = NSPoint(x: from.minX + 60, y: from.midY)
      let onIcon = NSPoint(x: icon.midX, y: icon.midY)
      var n = 0
      @MainActor func post(_ type: NSEvent.EventType, _ p: NSPoint) {
        n += 1
        if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: w.windowNumber, context: nil, eventNumber: 40_000 + n, clickCount: 1,
                                      pressure: type == .leftMouseUp ? 0 : 1) {
          E2EVirtualPointer.track(e)
          NSApp.postEvent(e, atStart: false)
        }
      }
      @MainActor func glide(_ a: NSPoint, _ b: NSPoint, steps: Int = 12) async {
        for k in 1...steps {
          let t = CGFloat(k) / CGFloat(steps)
          post(.leftMouseDragged, NSPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
          await ctx.sleep(0.012)  // real-time pointer drag cadence.
        }
      }
      if let content = w.contentView {
        let hit = content.hitTest(content.convert(start, from: nil))
        ctx.log("drag start rect=\(from) hit=\(String(describing: hit.map { type(of: $0) }))")
      }
      post(.leftMouseDown, start)
      _ = await ctx.poll(timeout: 0.5) { row.pointerPressed }
      ctx.log("drag mouse down registered=\(row.pointerPressed)")
      await glide(start, NSPoint(x: start.x + 4, y: start.y + 14), steps: 3)
      await glide(NSPoint(x: start.x + 4, y: start.y + 14), onIcon)
      ctx.log("drag on the box active=\(app.sidebar.tabDrag != nil) icon=\(row.iconFrame) row=\(row.rowFrame) point=\(onIcon)")
      // Held on the box: the row opens (250 ms, then its animation).
      _ = await ctx.poll(timeout: 1.5, interval: 0.025) {
        post(.leftMouseDragged, onIcon)
        return row.isInteractive
      }
      ctx.expect(row.isInteractive, "a page held on the box opens the row")
      let tile = try ctx.unwrap(rowTile(d, dst.ws), "the target's tile in the row")
      let onTile = NSPoint(x: tile.midX, y: tile.midY)
      await glide(onIcon, onTile)
      let dstID = UUID(uuidString: dst.ws)
      _ = await ctx.poll(timeout: 0.5, interval: 0.02) {
        post(.leftMouseDragged, onTile)
        return dstID.map { app.sidebar.tabDrag?.hoveredTarget == .workspace($0) } ?? false
      }
      _ = ctx.capture(w, "workspace-row-page-drop")
      post(.leftMouseUp, onTile)
      try await ctx.waitUntil("the page moved to that workspace", timeout: 3) {
        ctx.order(d, dst.ws).contains(page) && !ctx.order(d, src.ws).contains(page)
      }
      ctx.expect(ctx.order(d, src.ws).contains(src["stay"] ?? ""), "the other page stayed")
    }

    s.test("workspace row: native carousel holds, hands off, rejects stale tokens and keeps its glyph anchor", requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      // The row under the title, its drip from the title's icon.
      try await workspaceTitleOpensRow(ctx, app)
      let a = try await ctx.workspace(d, "I", tree: [("native A", [])])
      _ = try await ctx.workspace(d, "A much wider workspace title", tree: [("native B", [])])
      _ = try await ctx.workspace(d, "Past it", tree: [("native C", [])])
      await d.e2eSelectWorkspace(id: a.ws)
      try await ctx.waitUntil("workspace a selected", timeout: 3) { d.e2eCurrentWorkspaceID() == a.ws }
      try await self.sidebarAtRest(ctx, "workspace a settled", in: w)
      let row = try ctx.unwrap(app.workspaceRow, "workspace row controller")
      let original = try ctx.unwrap(app.currentWorkspace, "current")
      let list = WorkspaceRing.workspaces(in: app.library, showing: original)
      let index = try ctx.unwrap(list.firstIndex(of: original), "current index")
      let next = list[index + 1]
      let native = try ctx.unwrap(row.swipe.view, "native carousel")
      let oldAnchor = row.currentGlyphFrame()
      let token = try ctx.unwrap(row.debugBeginSwipe(), "swipe token")
      row.debugSwipe(token, amount: -0.3)
      ctx.expect(native.isCompositing && !native.liveIsHidden, "native subtree and cached neighbors compose the swipe")
      ctx.expect(native.nextPreviewHasInk, "next workspace preview contains visible pixels")
      try await self.sidebarAtRest(ctx, "native swipe held", in: w)
      _ = ctx.capture(w, "native-swipe-held")
      _ = await ctx.poll(timeout: 1.25) { !row.swipe.isActive }
      ctx.expect(row.swipe.isActive, "stationary fingers do not trip the old one-second watchdog")
      let layouts = SidebarCellCounters.layouts
      let start = CACurrentMediaTime()
      for i in 0..<120 { row.debugSwipe(token, amount: -0.3 - CGFloat(i) / 200) }
      let ms = (CACurrentMediaTime() - start) * 1000
      ctx.log("120 native updates ms=\(ms), row layouts=\(SidebarCellCounters.layouts - layouts)")
      ctx.expect(SidebarCellCounters.layouts == layouts, "progress packets never lay out table rows")
      native.beginMotionSample()
      for i in 0..<30 {
        row.debugSwipe(token, amount: -0.9 - CGFloat(i) / 300)
        await ctx.sleep(0.016)  // 60 Hz real-time motion-sampling window.
      }
      native.endMotionSample()
      ctx.log("continuous-motion frame gap ms=\(native.maxMovingFrameGap * 1000)")
      row.debugSwipe(token, amount: -1, complete: true)
      try await ctx.waitUntil("handoff completes", timeout: 3) { !row.swipe.isActive }
      ctx.expect(app.currentWorkspace === next, "commit switches exactly once")
      ctx.expect(!native.liveIsHidden, "real list visible after handoff")
      ctx.expect(app.dragController.tabList?.listedWorkspaceID == next.id, "uncovered table contains the committed workspace")
      let anchor = row.currentGlyphFrame()
      // The icon leads the title, in the favicon column: another name never moves it.
      ctx.expect(abs(anchor.midX - oldAnchor.midX) < 0.5, "the icon keeps its place with the other workspace's name")
      let liveAnchor = try ctx.unwrap(row.glyphAnchor, "glyph native anchor")
      let rowView = try ctx.unwrap(row.view, "row native view")
      let converted = liveAnchor.convert(liveAnchor.bounds, to: rowView)
      ctx.expect(abs(anchor.midX - row.rowFrame.minX - converted.midX) < 0.5,
                 "drip source follows the new title glyph")
      ctx.log("native frame max gap ms=\(native.maxFrameGap * 1000), glyph x=\(anchor.midX)")
      let second = try ctx.unwrap(row.debugBeginSwipe(), "new gesture")
      row.debugSwipe(second, amount: 0.2)
      row.debugSwipe(token, amount: -1, complete: true)
      ctx.expect(row.swipe.isActive && abs(row.swipe.offset - 0.2 * row.swipe.pitch) < 0.01,
                 "old completion cannot alter a new gesture")
      row.debugSwipe(second, amount: 0, complete: true)
      ctx.expect(!row.swipe.isActive && !native.liveIsHidden, "cancel restores live table")
      row.debugSwipe(second, amount: -1, complete: true)
      ctx.expect(app.currentWorkspace === next, "a finished swipe's token changes nothing later")
      // ⌘↑ while a swipe toward the next workspace is still on its way: the key wins, the swipe never lands.
      try ctx.require(list.indices.contains(index + 2), "a workspace past the next", "\(list.count)")
      let raced = try ctx.unwrap(row.debugBeginSwipe(), "swipe raced by a key")
      row.debugSwipe(raced, amount: -0.6, ended: true)
      app.actions.goToPreviousWorkspace()
      row.debugSwipe(raced, amount: -1, complete: true)
      try await ctx.waitUntil("the raced swipe lets go", timeout: 3) { !row.swipe.isActive }
      ctx.expect(app.currentWorkspace === original, "a key that switched mid-swipe wins over the swipe's landing")
      app.actions.goToWorkspace(next)
      // ⌘↑ then ⌘↓ back to where the swipe began, before it lands: still the keys'.
      let returned = try ctx.unwrap(row.debugBeginSwipe(), "swipe raced by a round trip")
      row.debugSwipe(returned, amount: -0.6, ended: true)
      await ctx.sleep(0.01)  // let the settling spring begin before the key round trip interrupts it.
      app.actions.goToPreviousWorkspace()
      app.actions.goToNextWorkspace()
      row.debugSwipe(returned, amount: -1, complete: true)
      try await ctx.waitUntil("the round-tripped swipe lets go", timeout: 3) { !row.swipe.isActive }
      ctx.expect(app.currentWorkspace === next, "a round trip by key mid-swipe still wins over the swipe's landing")
      // Lifted short of halfway with no speed: Dew's own spring takes it back, no callback needed.
      let lifted = try ctx.unwrap(row.debugBeginSwipe(), "a lifted swipe")
      row.debugSwipe(lifted, amount: -0.4, ended: true)
      try await ctx.waitUntil("the lifted swipe settles by itself", timeout: 2) { !row.swipe.isActive }
      ctx.expect(!native.liveIsHidden && app.currentWorkspace === next, "it went back to where it began, the real list showing")
      row.iconClicked()
      try await ctx.waitUntil("row opens after handoff", timeout: 3) { row.isInteractive }
      try await self.sidebarAtRest(ctx, "drip after handoff", in: w)
      _ = ctx.capture(w, "native-swipe-drip-after-handoff")
    }

    // Found by hand: sluggish, hover sometimes never opening, quick swipes missed, a peeking sidebar
    // stuck, the drip going back to where the icon had been. The cause of most: the neighbors' screenshots froze the
    // main thread for up to 2 s. Every main-thread stall is measured here (the row's stall log, started for this test).
    s.test("workspace row: stays responsive (a click opens every time, quick swipes, a peeking sidebar, the drip follows the box)",
           requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      if row.startStallLog() { ctx.onCleanup { row.stopStallLog() } }
      let short = try await ctx.workspace(d, "R", tree: [("short 1", []), ("short 2", [])])
      let long = try await ctx.workspace(d, "A far longer workspace name", tree: [("long 1", [])])
      _ = try await ctx.workspace(d, "R3", tree: [("r3 1", [])])
      await d.e2eSelectWorkspace(id: short.ws)
      try await ctx.waitUntil("short current", timeout: 3) { d.e2eCurrentWorkspaceID() == short.ws }
      let away = try awayFromSidebar(ctx, w)
      await E2EInput.hover(to: away, in: w)
      try await self.sidebarAtRest(ctx, "idle before stall log", in: w)
      // The neighbors' previews are built on the main thread from 0.25 s after the switch: not a stall of what follows.
      _ = await ctx.poll(timeout: 5) { row.swipe.view?.previewsWarmForTesting ?? true }
      row.maxStall = 0

      // Click: opens every time, and closes on click again.
      var opens: [Int] = []
      for cycle in 0..<8 {
        let icon = try await ctx.visibleControl("sidebar.allWorkspaces", in: w, "the box at the bottom left")
        let started = CACurrentMediaTime()
        await E2EInput.click(at: NSPoint(x: icon.midX, y: icon.midY), in: w)
        try await ctx.waitUntil("cycle \(cycle): clicking opens the row", timeout: 2) { row.isInteractive }
        opens.append(Int((CACurrentMediaTime() - started) * 1000))
        await E2EInput.click(at: NSPoint(x: icon.midX, y: icon.midY), in: w)
        try await ctx.waitUntil("cycle \(cycle): clicking again closes it", timeout: 2) { !row.isVisible }
        try await self.sidebarAtRest(ctx, "cycle \(cycle) closed", in: w)
      }
      ctx.log("click → open ms: \(opens), stall max ms=\(Int(row.maxStall * 1000))")
      ctx.expect(opens.allSatisfy { $0 < 1200 }, "the row opens promptly every time")

      // Quick swipes, as a person swipes: each new gesture starts while the last one is still settling.
      // Caught on its way, a swipe switches to where it was going with the column staying put, and a flick the same way
      // goes one further, so quick swipes keep going; a swipe back from a caught one returns.
      let list = WorkspaceRing.workspaces(in: app.library, showing: app.currentWorkspace)
      let start = try ctx.unwrap(app.currentWorkspace.flatMap { list.firstIndex(of: $0) }, "current index")
      try ctx.require(list.indices.contains(start + 2), "two workspaces after the current one", "\(list.count) from \(start)")
      @MainActor func index() -> Int? { app.currentWorkspace.flatMap { list.firstIndex(of: $0) } }
      // A flick from where the column is: 0.4 of a workspace in 48 ms, then the fingers lift.
      @MainActor func flick(_ token: UUID, _ direction: CGFloat) async {
        let base = row.swipe.offset / row.swipe.pitch
        for step in 1...4 {
          row.debugSwipe(token, amount: base + direction * CGFloat(step) / 10)
          await ctx.sleep(0.012)  // real-time flick velocity pacing.
        }
        row.debugSwipe(token, amount: base + direction * 0.4, ended: true)
      }
      @MainActor func landed(_ what: String) async throws {
        try await ctx.waitUntil(what, timeout: 3) { !row.swipe.isActive && row.swipe.view?.isCovered == false }
      }
      await flick(try ctx.unwrap(row.debugBeginSwipe(), "swipe 1"), -1)
      await ctx.sleep(0.06)  // catch the settling spring mid-flight.
      let second = try ctx.unwrap(row.debugBeginSwipe(), "swipe 2, catching the first on its way")
      ctx.expect(index() == start + 1, "caught on its way, the first swipe switched to where it was going")
      // As caught (the spring stepped to the catch's moment), and after the switch: one pitch apart, the same place.
      let firstCatch = try ctx.unwrap(row.debugLastCatch, "the catch")
      ctx.expect(abs(firstCatch.after - row.swipe.pitch - firstCatch.before) < 1,
                 "caught where it was: the column didn't move (\(firstCatch.before) → \(firstCatch.after - row.swipe.pitch))")
      ctx.log("caught: list ready=\(String(describing: row.lastSupersedeListed)) covered=\(String(describing: row.lastSupersedeCovered))")
      ctx.expect(row.lastSupersedeListed == true || row.lastSupersedeCovered == true,
                 "the real column never shows the old list: it's ready, or the landed preview stands in for it")
      await flick(second, -1)
      try await landed("the second swipe lands")
      ctx.expect(index() == start + 2, "two quick swipes on go two workspaces on (\(String(describing: index())) vs \(start + 2))")
      // Found by hand: a swipe back, then the fingers swipe forward again before it lands: it comes back.
      await flick(try ctx.unwrap(row.debugBeginSwipe(), "swipe 3"), 1)
      await ctx.sleep(0.06)  // catch swipe 3 mid-flight.
      let caught = try ctx.unwrap(row.debugBeginSwipe(), "swipe 4, catching it")
      let from = row.swipe.offset / row.swipe.pitch
      for step in 1...8 {
        row.debugSwipe(caught, amount: from - CGFloat(step) * 0.05)
        await ctx.sleep(0.016)  // 60 Hz reversal drag cadence.
      }
      row.debugSwipe(caught, amount: from - 0.4, ended: true)
      try await landed("the caught swipe lands")
      ctx.expect(index() == start + 2, "swiped back from where it was caught, it lands where it began (\(String(describing: index())))")
      // Two quick swipes back: where it all started.
      await flick(try ctx.unwrap(row.debugBeginSwipe(), "swipe 5"), 1)
      await ctx.sleep(0.06)  // catch swipe 5 mid-flight.
      await flick(try ctx.unwrap(row.debugBeginSwipe(), "swipe 6"), 1)
      try await landed("the last swipe has handed off")
      ctx.expect(index() == start, "two swipes on and two back land where they started (\(String(describing: index())) vs \(start))")
      ctx.expect(row.swipe.view?.liveIsHidden == false, "the real column shows after quick swipes")
      try await ctx.waitUntil("the next workspace's preview is drawn and waiting", timeout: 3) {
        row.swipe.view?.nextPreviewHasInk == true
      }
      ctx.expect(row.swipe.view?.nextPreviewHasInk == true, "the next workspace's preview is drawn and waiting")
      // Previews draw look-alike rows, cheaply; the hand-over must not jump, so the current
      // workspace's (parked) preview and the real column match, pixel for pixel within anti-aliasing.
      try await ctx.waitUntil("the current workspace's preview is parked", timeout: 3) {
        row.swipe.view?.debugPreviewMismatch(height: 1) != nil
      }
      let mismatch = try ctx.unwrap(row.swipe.view?.debugPreviewMismatch(height: 260), "preview comparison")
      ctx.log("preview vs real column: \(String(format: "%.2f", mismatch * 100)) % of pixels differ (images in \(NSTemporaryDirectory()))")
      ctx.expect(mismatch < 0.02, "the preview looks like the real column (\(String(format: "%.2f", mismatch * 100)) % differ)")
      ctx.log("after quick swipes: stall max ms=\(Int(row.maxStall * 1000))")

      // Click still works right after swiping.
      let icon = try await ctx.visibleControl("sidebar.allWorkspaces", in: w, "the box at the bottom left")
      await E2EInput.click(at: NSPoint(x: icon.midX, y: icon.midY), in: w)
      try await ctx.waitUntil("click opens the row after the swipes", timeout: 2) { row.isInteractive }

      // A workspace with a longer name picked: the closing drip goes back into the box.
      let longWorkspace = try ctx.unwrap(app.library.workspace(withID: try ctx.unwrap(UUID(uuidString: long.ws), "id")), "long")
      // A real profile has many workspaces: scroll it into the row's view first.
      row.view?.reveal(longWorkspace)
      try await ctx.waitUntil("the long workspace's tile in view", timeout: 2) { rowTile(d, long.ws) != nil }
      let tile = try ctx.unwrap(rowTile(d, long.ws), "the long workspace's tile")
      let glyphWhileOpen = row.currentGlyphFrame()
      await E2EInput.hover(to: NSPoint(x: icon.midX, y: tile.midY), in: w)
      await E2EInput.click(at: NSPoint(x: tile.midX, y: tile.midY), in: w)
      var lastSource: CGPoint?
      _ = await ctx.poll(timeout: 0.8, interval: 0.008) {
        if let s = row.view?.dripSourceForTests { lastSource = s }
        return !row.isVisible
      }
      try await ctx.waitUntil("the pick closes the row", timeout: 2) { !row.isVisible && app.currentWorkspace === longWorkspace }
      // The drip up from the box is the one down from a title, upside down: its source is measured from the row's bottom.
      let expected = CGPoint(x: glyphWhileOpen.midX - row.rowFrame.minX, y: row.rowFrame.maxY - glyphWhileOpen.midY)
      ctx.log("glyph while open x=\(glyphWhileOpen.midX); drip's last source \(String(describing: lastSource)), the box \(expected)")
      if let lastSource {
        ctx.expect(hypot(lastSource.x - expected.x, lastSource.y - expected.y) < 1.5, "the drip went back into the box while closing")
      } else {
        ctx.expect(false, "the closing drip was sampled")
      }

      // A hidden sidebar peeks from the left edge, settles, and goes when the pointer leaves.
      let layout = app.layout
      app.setLeftPanel(showing: false, floating: true)
      await E2EInput.hover(to: away, in: w)
      try await ctx.waitUntil("hidden", timeout: 2) { !layout.showLeftPanel }
      try await self.windowAtRest(ctx, "sidebar hidden", in: w)
      let height = try ctx.unwrap(w.contentView, "content").bounds.height
      _ = await ctx.poll(timeout: 1.5, interval: 0.15) {
        if !layout.showLeftPanel { await E2EInput.hover(to: NSPoint(x: 0.5, y: height / 2), in: w) }
        return layout.showLeftPanel
      }
      try await ctx.waitUntil("the left edge reveals the sidebar", timeout: 2) { layout.showLeftPanel }
      try await ctx.waitUntil("peeking sidebar slid in", timeout: 2) {
        (E2EViewFrames.frame("sidebar", in: w, pastLeftEdge: true)?.minX ?? -1) >= 0
      }
      try await self.windowAtRest(ctx, "peeking sidebar settled", in: w)
      let panel = E2EViewFrames.frame("sidebar", in: w, pastLeftEdge: true)
      ctx.log("peeking sidebar frame \(String(describing: panel))")
      ctx.expect((panel?.minX ?? -1) >= 0, "the peeking sidebar has fully slid in")
      await E2EInput.hover(to: away, in: w)
      try await ctx.waitUntil("it goes when the pointer leaves", timeout: 2) { !layout.showLeftPanel }

      ctx.log("stall max ms=\(Int(row.maxStall * 1000))")
      ctx.expect(row.maxStall < 0.3, "no main-thread stall of 300 ms or more (\(Int(row.maxStall * 1000)) ms)")
    }

    // The settings popover's extensions are the workspace's, as tiles: a click opens one, the badge at
    // its corner pins it to the title or unpins it, "+" adds one.
    s.test("workspace row: the title's ⋯ lists the workspace's extensions; the badge pins and unpins one, a click opens it",
           requires: shell.union([.realEngine])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let system = try ctx.unwrap(app.extensions, "extensions")
      let model = system.model
      // A short name: the pinned icons give way to a long one before it shortens.
      let home = try await ctx.workspace(d, "Ext", tree: [("e1", [])])
      await d.e2eSelectWorkspace(id: home.ws)
      try await ctx.waitUntil("home current", timeout: 3) { d.e2eCurrentWorkspaceID() == home.ws }
      let wsID = try ctx.unwrap(UUID(uuidString: home.ws), "workspace id")
      let probe = try await ctx.probeExtension()
      try await ctx.waitUntil("Dew lists the probe", timeout: 10) { model.installed.contains { $0.id == probe.id } }
      let scopeBefore = model.scope(of: probe.id, in: wsID)
      model.move(probe.id, to: .workspace(wsID), from: wsID)
      model.setPinned(probe.id, in: wsID, pinned: false)
      ctx.onCleanup {
        if system.openExtensionID(in: wsID) != nil { system.togglePopup(probe.id) }
        app.library.workspace(withID: wsID)?.liveState.editingAttribute = nil
        // The popup took the keys: the next tests' swipes and keys go to the main window only while it's key.
        w.makeKeyAndOrderFront(nil)
        model.setPinned(probe.id, in: wsID, pinned: false)
        model.move(probe.id, to: scopeBefore, from: wsID)
      }
      @MainActor func openSettings() async throws {
        let title = try ctx.unwrap(E2EViewFrames.frame("sidebar.workspaceTitle", in: w), "the title")
        await E2EInput.hover(to: NSPoint(x: title.maxX - 2, y: title.midY), in: w)
        try await ctx.waitUntil("the ⋯ shows", timeout: 1) { E2EViewFrames.frame("workspaceRow.settings", in: w) != nil }
        try await self.sidebarAtRest(ctx, "⋯ settled", in: w)
        let more = try ctx.unwrap(E2EViewFrames.frame("workspaceRow.settings", in: w), "the title's ⋯")
        await E2EInput.hover(to: NSPoint(x: more.midX, y: more.midY), in: w)
        try await self.sidebarAtRest(ctx, "⋯ hovered", in: w)
        await E2EInput.click(at: NSPoint(x: more.midX, y: more.midY), in: w)
        try await ctx.waitUntil("the ⋯ opens the settings with the probe's tile and +", timeout: 3) {
          windowShowing("workspaceSettings.extension.\(probe.id)") != nil && windowShowing("workspaceSettings.addExtension") != nil
        }
        if let found = windowShowing("workspaceSettings.addExtension") {
          try await self.windowAtRest(ctx, "settings popover settled", in: found.0)
        }
      }

      try await openSettings()
      if let found = windowShowing("workspaceSettings.addExtension") { _ = ctx.capture(found.0, "workspace-settings-extensions") }
      // The badge pins it to the top bar, and again unpins it; the settings stay open.
      for pinned in [true, false] {
        let (pw, badge) = try ctx.unwrap(windowShowing("workspaceSettings.extensionPin.\(probe.id)"), "the pin badge")
        await E2EInput.click(at: NSPoint(x: badge.midX, y: badge.midY), in: pw)
        try await ctx.waitUntil(pinned ? "the badge pins it" : "the badge unpins it", timeout: 2) {
          model.isPinned(probe.id, in: wsID) == pinned
        }
        try await ctx.waitUntil(pinned ? "its icon in the top bar" : "its icon out of the top bar", timeout: 2) {
          (E2EViewFrames.frame("extension.pinned.\(home.ws).\(probe.id)", in: w) != nil) == pinned
        }
        ctx.expect(app.currentWorkspace?.liveState.editingAttribute != nil, "the settings stay open")
      }
      // "+" opens its menu (one in a row once showed nothing).
      let menus = E2EMenuWatch()
      defer { menus.stop() }
      let (aw, add) = try ctx.unwrap(windowShowing("workspaceSettings.addExtension"), "the + tile")
      let before = menus.opened.count
      await E2EInput.click(at: NSPoint(x: add.midX, y: add.midY), in: aw)
      try await ctx.waitUntil("+ opens its menu", timeout: 2) { menus.opened.count > before }
      let addMenu = try ctx.unwrap(menus.opened.last, "the + menu")
      let addTitles = addMenu.items.map(\.title)
      ctx.log("+ menu: \(addTitles)")
      ctx.expect(addTitles.contains("Find extensions") && addTitles.contains("Manage extensions"), "its items", "\(addTitles)")
      let closedBefore = menus.closed
      addMenu.cancelTracking()
      try await ctx.waitUntil("the + menu closes", timeout: 2) { menus.closed > closedBefore }
      try await ctx.waitUntil("the settings are still open", timeout: 2) { app.currentWorkspace?.liveState.editingAttribute != nil }

      // A click on the tile opens the extension, from the top bar (the settings close first).
      let (tw, tile) = try ctx.unwrap(windowShowing("workspaceSettings.extension.\(probe.id)"), "the probe's tile")
      await E2EInput.click(at: NSPoint(x: tile.midX, y: tile.midY), in: tw)
      try await ctx.waitUntil("the tile opens the extension and the settings close", timeout: 5) {
        system.openExtensionID(in: wsID) == probe.id && app.currentWorkspace?.liveState.editingAttribute == nil
      }
      ctx.expect(!model.isPinned(probe.id, in: wsID), "opening it doesn't pin it")
      system.togglePopup(probe.id)
      try await ctx.waitUntil("the popup closes", timeout: 3) { system.openExtensionID(in: wsID) == nil }
      // Nothing is left counted as open (each one stops the sidebar's swipes).
      _ = await ctx.poll(timeout: 1) {
        !app.layout.showingLeftPanelPopover && !app.layout.showingExtensionPopover && !app.isAnyModalShowing
      }
      ctx.log("after: left-panel popover=\(app.layout.showingLeftPanelPopover) extension popover=\(app.layout.showingExtensionPopover) modal=\(app.isAnyModalShowing) key=\(w.isKeyWindow)")
      ctx.expect(!app.layout.showingLeftPanelPopover, "the settings popover isn't counted as open after it closed")
      ctx.expect(!app.layout.showingExtensionPopover && !app.isAnyModalShowing, "no extension popup nor modal counted as open")
    }

    // In a quick chain of swipes only the last workspace's page shows;
    // the ones passed through are never shown, created or focused. A single swipe is unchanged (never held).
    s.test("workspace row: a quick swipe chain shows only the last workspace's page; a single swipe never holds; a key lets go",
           requires: shell.union([.foreground, .realEngine])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      let url = try ctx.fixture("/theme/none.html")
      var trees: [E2ETree] = []
      for k in 0..<4 { trees.append(try await ctx.workspace(d, "Chain \(k)", tree: [("chain page \(k)", [])], urls: [url])) }
      let list = WorkspaceRing.workspaces(in: app.library, showing: app.currentWorkspace)
      let spaces = try trees.map { tree in try ctx.unwrap(list.first { $0.id.uuidString == tree.ws }, "workspace \(tree.ws)") }
      let indices = spaces.compactMap { list.firstIndex(of: $0) }
      guard indices == Array(indices[0]..<(indices[0] + 4)) else { try ctx.skip("fixture workspaces aren't side by side") }
      let pages = try spaces.map { try ctx.unwrap($0.tabs.first, "page of \($0.id)") }
      await d.e2eSelectWorkspace(id: trees[0].ws)
      // A switch preserves an empty selection. Give each destination its page while offscreen so the chain
      // can show the last one without creating browsers for those it passes through.
      for i in spaces.indices.dropFirst() { app.actions.setPrimary(pages[i], in: spaces[i]) }
      try await ctx.waitUntil("first workspace shown", timeout: 5) { app.displayedPrimaryTab === pages[0] }
      _ = try await ctx.readyBrowser(d, w, try ctx.unwrap(pages[0].id.uuidString, "page"))
      try await self.windowAtRest(ctx, "first workspace settled", in: w)

      @MainActor func flick(_ direction: CGFloat, completes: Bool) async throws {
        let token = try ctx.unwrap(row.debugBeginSwipe(), "swipe")
        for step in 1...6 {
          row.debugSwipe(token, amount: direction * 0.1 * CGFloat(step))
          await ctx.sleep(0.016)
        }
        row.debugSwipe(token, amount: direction * 0.6, ended: true)
        await ctx.sleep(0.016)
        row.debugSwipe(token, amount: direction * 0.75)
        if completes {
          await ctx.sleep(0.016)
          row.debugSwipe(token, amount: direction, complete: true)
        }
      }

      // A single swipe there and back: never held, each page shown as it lands.
      let holds = app.presentationHolds
      try await flick(-1, completes: true)
      try await ctx.waitUntil("single swipe shows its page", timeout: 5) { app.displayedPrimaryTab === pages[1] }
      ctx.expect(app.presentationHolds == holds && app.presentationHold == nil, "a single swipe never holds the panes")
      try await ctx.waitUntil("handed off", timeout: 3) { !row.swipe.isActive }
      try await self.sidebarAtRest(ctx, "single swipe settled", in: w)
      try await flick(1, completes: true)
      try await ctx.waitUntil("back on the first", timeout: 5) { app.displayedPrimaryTab === pages[0] }
      try await ctx.waitUntil("handed off", timeout: 3) { !row.swipe.isActive }
      try await self.sidebarAtRest(ctx, "return swipe settled", in: w)
      let shownBefore = app.displayedPrimaryTab
      let second = pages[2], third = pages[3]
      ctx.expect(app.runtime.browser(for: second) == nil && app.runtime.browser(for: third) == nil, "pages 2 and 3 not loaded yet")

      // A chain of three: 0 → 1 → 2 → 3, each new gesture landing the last one still settling.
      SwitchCost.reset()
      try await flick(-1, completes: false)
      try await flick(-1, completes: false)
      ctx.expect(app.presentationHold != nil, "the chain holds the panes")
      ctx.expect(app.displayedPrimaryTab === shownBefore, "the panes still show where the chain began")
      try await flick(-1, completes: true)
      try await ctx.waitUntil("the chain settles", timeout: 5) { app.presentationHold == nil }
      ctx.expect(app.currentWorkspace === spaces[3], "the chain landed three workspaces on")
      ctx.expect(app.displayedPrimaryTab === third, "the last workspace's page is shown")
      ctx.expect(app.runtime.browser(for: second) == nil, "the page passed through was never created")
      ctx.log("chain: changed panes \(SwitchCost.stats["refresh.changedPanes"]?.count ?? 0), held refreshes \(SwitchCost.stats["refresh.held"]?.count ?? 0)")
      ctx.expect(SwitchCost.stats["refresh.changedPanes"]?.count == 1, "the panes changed once for the whole chain")
      _ = ctx.capture(w, "chain-settled")

      // A key during a chain lets the panes go at once.
      try await ctx.waitUntil("handed off", timeout: 3) { !row.swipe.isActive }
      try await self.sidebarAtRest(ctx, "chain handoff settled", in: w)
      try await flick(1, completes: false)
      try await flick(1, completes: false)
      ctx.expect(app.presentationHold != nil, "held again")
      await E2EInput.press(.escape, in: w)
      ctx.expect(app.presentationHold == nil, "a key lets the panes go at once")
      try await ctx.waitUntil("the last landed workspace's page shows", timeout: 5) {
        app.displayedPrimaryTab === app.currentWorkspace?.primaryTab
      }
      try await ctx.waitUntil("the swipe left on screen is released", timeout: 3) { !row.swipe.isActive }

      // Anything else asking for the pages now (a command, a menu, the CLI) ends the hold too.
      try await self.sidebarAtRest(ctx, "post-escape settled", in: w)
      try await flick(-1, completes: false)
      try await flick(-1, completes: false)
      ctx.expect(app.presentationHold != nil, "held once more")
      await ctx.sleep(0.25)  // brief real-time hold before an outside refresh interrupts it.
      app.refreshDisplayedTabs(immediately: true)
      ctx.expect(app.presentationHold == nil, "a request for the pages from outside the swipe lets them go")
      ctx.expect(app.displayedPrimaryTab === app.currentWorkspace?.primaryTab, "and shows the current workspace's page")
      try await ctx.waitUntil("released", timeout: 3) { !row.swipe.isActive }
    }

    // A swipe's page comes in once: put back for a frame (the leaving one) or put in again (the arriving one), each move
    // in or out of the window has the engine sync the page's surface, and the window's frames wait for the page to draw
    // (a dark card, then a held frame before the page). The window then takes the arriving workspace's appearance.
    s.test("workspace row: a swipe's page joins its card once as it lands, and the window takes the workspace's appearance",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      let (scheme, appearance) = (app.colorScheme, NSApp.appearance)
      ctx.onCleanup {
        NSApp.appearance = appearance
        app.colorScheme = scheme
      }
      // Magic in a light Mac: a dark page's workspace is dark, a light page's light, so the landing changes the window's
      // appearance and its colors.
      NSApp.appearance = NSAppearance(named: .aqua)
      try await ctx.waitUntil("the palette has the Mac's appearance (light)", timeout: 3) { !app.palette.systemIsDark }
      app.colorScheme = .magic
      var spaces: [Workspace] = []
      var pages: [BrowserTab] = []
      for (k, page) in ["/theme/night.html", "/theme/cream.html"].enumerated() {
        let tree = try await ctx.workspace(d, "Lands once \(k)", tree: [("lands once \(k)", [])], urls: [try ctx.fixture(page)])
        await d.e2eSelectWorkspace(id: tree.ws)
        let tab = try ctx.unwrap(UUID(uuidString: tree.order[0]).flatMap(app.findTab), "page \(k)")
        app.actions.goToTab(tab)
        _ = try await ctx.readyBrowser(d, w, tab.id.uuidString)
        try await ctx.waitUntil("page \(k) told its colors", timeout: 10) {
          tab.liveState.themeColor != nil && tab.liveState.pageTopColor != nil
        }
        spaces.append(try ctx.unwrap(app.library.workspace(withID: UUID(uuidString: tree.ws)!), "workspace \(k)"))
        pages.append(tab)
      }
      let list = app.library.visibleWorkspacesInThisWindow
      guard let first = list.firstIndex(of: spaces[0]), list.firstIndex(of: spaces[1]) == first + 1 else {
        try ctx.skip("fixture workspaces aren't side by side")
      }
      app.actions.goToWorkspace(spaces[0])
      try await ctx.waitUntil("the dark workspace's page shown, the next one's preview waiting", timeout: 5) {
        guard app.displayedPrimaryTab === pages[0], let view = row.swipe.view else { return false }
        return view.previewsSettledForTesting && view.debugPreviewID(at: 1) == spaces[1].id
      }
      try await self.windowAtRest(ctx, "dark workspace settled before swipe", in: w)

      ShellPerfCounters.enabled = true
      ShellPerfCounters.reset()
      ctx.onCleanup {
        ShellPerfCounters.enabled = false
        ShellPerfCounters.reset()
      }
      // As the swipe film: a little over halfway in a quarter of a second, then let go, and the spring lands it.
      let token = try ctx.unwrap(row.debugBeginSwipe(), "swipe")
      for step in 1...16 {
        row.debugSwipe(token, amount: -0.04 * CGFloat(step))
        await ctx.sleep(0.016)
      }
      row.debugSwipe(token, amount: -0.66, ended: true)
      try await ctx.waitUntil("landed on the light workspace", timeout: 5) { app.currentWorkspace === spaces[1] }
      try await ctx.waitUntil("handed off", timeout: 5) { !row.swipe.isActive && row.swipe.view?.isCovered != true }
      // Past the 100 ms page refresh a landing asks for: a second attach would come with it.
      _ = await ctx.poll(timeout: 0.5) { ShellPerfCounters.browserAttaches > 1 }
      let attaches = ShellPerfCounters.browserAttaches
      ShellPerfCounters.enabled = false
      ctx.log("landing: \(attaches) attach(es)")
      ctx.expect(app.displayedPrimaryTab === pages[1], "the light workspace's page is shown")
      ctx.expectEqual(attaches, 1, "the page joined its card once (the leaving page never came back in)")
      ctx.expect(!ColorMath.isDark(w.effectiveAppearance), "the window took the light workspace's appearance")
    }

    // A settling swipe puts the pages it will land on under the panes' pages and shows them to the engine
    // (`AppState.warmSwipeLanding`), so a page whose picture the engine dropped while hidden has drawn by the landing.
    // However the swipe ends, only the pages shown stay live and in the window, and the page in front has the keyboard.
    s.test("workspace row: a settling swipe's pages go under the panes' pages; after it, only the pages shown are live and the one in front has the keyboard",
           timeout: 180, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      let f = try ctx.unwrap(ctx.fixtures, "fixtures")
      // WebKit pages: the fixtures' own origin, routed to WebKit with the switch on; Chromium pages: the other origin.
      let base = try ctx.fixture("/")
      DRMRouteMatcher.e2eHosts = [try ctx.unwrap(base.host, "host") + ":" + String(try ctx.unwrap(base.port, "port"))]
      let wasSwitch = app.preferences.playProtectedVideoWithWebKit
      app.preferences.playProtectedVideoWithWebKit = true
      app.runtime.webKitRouting.settingChanged()
      ctx.onCleanup {
        DRMRouteMatcher.e2eHosts = []
        app.preferences.playProtectedVideoWithWebKit = wasSwitch
        app.runtime.webKitRouting.settingChanged()
        app.effects.setSplitScreen(open: false)
      }

      @MainActor func make(_ name: String, _ urls: [URL]) async throws -> Workspace {
        let tree = try await ctx.workspace(d, name, tree: urls.indices.map { ("\(name) \($0)", []) }, urls: urls)
        let ws = try ctx.unwrap(app.library.workspace(withID: UUID(uuidString: tree.ws)!), name)
        await d.e2eSelectWorkspace(id: tree.ws)
        if let front = tree.order.first.flatMap(UUID.init(uuidString:)).flatMap(app.findTab) {
          app.actions.goToTab(front)
          _ = try await ctx.readyBrowser(d, w, front.id.uuidString)
        }
        return ws
      }
      let a = try await make("Warm A", [f.url("/tab", ["n": "warm-a"], alt: true)])
      let b = try await make("Warm B", [f.url("/tab", ["n": "warm-b"], alt: true)])
      let k = try await make("Warm WebKit", [f.url("/tab", ["n": "warm-k"])])
      let e = try await make("Warm empty", [])
      var splits: [Workspace] = []
      for n in 1...2 {
        let ws = try await make("Warm split \(n)", [f.url("/tab", ["n": "warm-s\(n)"], alt: true)])
        let side = try ctx.unwrap(app.actions.createTab(in: ws, url: f.url("/tab", ["n": "warm-s\(n)-side"], alt: true),
                                                        switchToTab: true, displayInSideView: true), "side page \(n)")
        app.effects.setSplitScreen(open: true)
        try await ctx.waitUntil("side page \(n) shows", timeout: 15) {
          guard let b = app.runtime.browser(for: side) else { return false }
          return b.view.window === w && !b.state.isLoading
        }
        splits.append(ws)
      }
      let spaces = [a, b, k, e] + splits
      let list = app.library.visibleWorkspacesInThisWindow
      guard let first = list.firstIndex(of: a), spaces.indices.allSatisfy({ list.indices.contains(first + $0) && list[first + $0] === spaces[$0] }) else {
        try ctx.skip("fixture workspaces aren't side by side")
      }
      try ctx.require(k.primaryTab.flatMap { app.runtime.browser(for: $0) }?.pageEngine == .webkit, "the WebKit workspace's page is WebKit's")
      let pages = spaces.flatMap { [$0.primaryTab, $0.secondaryTab].compactMap { $0 } }.filter { !$0.isNewPage }

      @MainActor func settle(on ws: Workspace, _ what: String) async throws {
        try await ctx.waitUntil("\(what): settled on \(ws.displayTitle)", timeout: 6) {
          app.currentWorkspace === ws && !row.swipe.isActive && row.swipe.view?.isCovered != true
            && app.presentationHold == nil && app.swipeWarmTabs.isEmpty
        }
        // Past the switch's hide after its commit.
        await ctx.sleep(0.25)
        let shown = Set(app.windowVisibleTabs.map(\.id))
        let live = pages.filter { app.runtime.visibleTabIDs.contains($0.id) }.map(\.id)
        ctx.expectEqual(Set(live), shown.intersection(pages.map(\.id)), "\(what): only the pages shown are live")
        let shownViews = app.windowVisibleTabs.compactMap { app.runtime.shownView(for: $0) }
        let inPanes = [app.mainBrowserContainer, app.sideBrowserContainer].flatMap { $0?.subviews ?? [] }
        ctx.expect(inPanes.allSatisfy { view in shownViews.contains { $0 === view } }, "\(what): no page left in a pane besides the pages shown",
                   "\(inPanes.count) in the panes, \(shownViews.count) shown")
        let front = app.focusedTab.flatMap { app.runtime.browser(for: $0) }
        ctx.expect(front == nil || PageActivation.last === front.map { $0 as AnyObject }, "\(what): the page in front is the active page")
        for page in pages where !shown.contains(page.id) {
          guard let view = app.runtime.browser(for: page)?.view, let responder = w.firstResponder as? NSView else { continue }
          ctx.expect(!responder.isDescendant(of: view), "\(what): the keyboard isn't in a page not shown")
        }
      }
      @MainActor func start(on ws: Workspace, _ what: String) async throws {
        app.actions.goToWorkspace(ws)
        try await ctx.waitUntil("\(what): on \(ws.displayTitle), its neighbors' previews ready", timeout: 6) {
          app.currentWorkspace === ws && !row.swipe.isActive && row.swipe.view?.previewsSettledForTesting == true
        }
        try await settle(on: ws, "\(what) (before)")
      }
      /// A swipe as the film's: a little over halfway in a sixth of a second, then let go (+1 back, −1 forward).
      @MainActor func swipe(_ direction: CGFloat) async throws {
        let token = try ctx.unwrap(row.debugBeginSwipe(), "swipe")
        for step in 1...10 {
          row.debugSwipe(token, amount: direction * 0.06 * CGFloat(step))
          await ctx.sleep(0.016)
        }
        row.debugSwipe(token, amount: direction * 0.65, ended: true)
      }
      /// Right after the lift: `to`'s pages that the panes show now went under them, and are live; the page in front is
      /// still the active one.
      @MainActor func expectWarm(_ to: Workspace, side: Bool, _ what: String) {
        let leaving = app.focusedTab.flatMap { app.runtime.browser(for: $0) }
        var wanted = [to.primaryTab].compactMap { $0 }
        if side, let s = to.secondaryTab { wanted.append(s) }
        for page in wanted {
          ctx.expect(app.swipeWarmTabs.contains { $0 === page }, "\(what): \(page.title ?? "a page") went under its pane's page at the lift")
          ctx.expect(app.runtime.visibleTabIDs.contains(page.id), "\(what): \(page.title ?? "a page") is live while the spring runs")
        }
        if let container = app.mainBrowserContainer, let view = to.primaryTab.flatMap({ app.runtime.shownView(for: $0) }) {
          ctx.expect(view.superview === container && container.subviews.last !== view, "\(what): under the page in front, not over it")
        }
        ctx.expect(leaving == nil || PageActivation.last === leaving.map { $0 as AnyObject }, "\(what): the page in front is still the active one")
      }

      try await ctx.step("a single swipe to a Chromium page") {
        try await start(on: a, "single")
        try await swipe(-1)
        expectWarm(b, side: false, "single")
        try await settle(on: b, "single")
      }
      try await ctx.step("a single swipe to a WebKit page") {
        try await swipe(-1)
        expectWarm(k, side: false, "WebKit")
        try await settle(on: k, "WebKit")
      }
      try await ctx.step("a swipe that settles back where it began warms nothing") {
        try await start(on: a, "back")
        let token = try ctx.unwrap(row.debugBeginSwipe(), "swipe")
        for amount in [-0.1, -0.2, -0.3, -0.25, -0.15, -0.08] as [CGFloat] {
          row.debugSwipe(token, amount: amount)
          await ctx.sleep(0.03)
        }
        await ctx.sleep(0.15)
        row.debugSwipe(token, amount: -0.08, ended: true)
        ctx.expect(app.swipeWarmTabs.isEmpty, "back: nothing went under the page")
        try await settle(on: a, "back")
      }
      try await ctx.step("a swipe caught as it settles and taken back") {
        try await swipe(-1)
        expectWarm(b, side: false, "caught")
        await ctx.sleep(0.05)
        try await swipe(1)
        try await settle(on: a, "caught")
      }
      try await ctx.step("quick swipes, each caught as it settles") {
        try await start(on: a, "quick")
        try await swipe(-1)
        await ctx.sleep(0.048)
        try await swipe(-1)
        await ctx.sleep(0.048)
        try await swipe(-1)
        try await settle(on: e, "quick")
      }
      try await ctx.step("to and from an empty workspace") {
        try await start(on: k, "empty")
        try await swipe(-1)
        ctx.expect(app.swipeWarmTabs.isEmpty, "to empty: nothing went under the page")
        try await settle(on: e, "to empty")
        let pageInFront = app.mainBrowserContainer?.subviews.isEmpty == false
        try await swipe(-1)
        ctx.expect(pageInFront || app.swipeWarmTabs.isEmpty, "from empty: a page goes under a page only")
        try await settle(on: splits[0], "from empty")
      }
      try await ctx.step("a split workspace to another") {
        try await start(on: splits[0], "split")
        try ctx.require(app.splitScreenShowsSideTab, "the split shows its side page")
        let side = PreviewLook(app, splits[1]).splitShowsSide
        ctx.log("split: the next workspace's split shows its side page on landing: \(side)")
        try await swipe(-1)
        expectWarm(splits[1], side: side, "split")
        try await settle(on: splits[1], "split")
      }
    }

    // The chain's cover over the page card: New Page's own backdrop when it lands on a New Page, from a New Page or from a
    // page (in the palette's background it turned the backdrop a flat beige), and in the card's own rounded corners (it
    // was square).
    s.test("workspace row: a swipe chain keeps the page card's rounded corners, and a New Page's color on a New Page",
           requires: shell.union([.realEngine])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      var trees: [E2ETree] = []
      for k in 0..<3 { trees.append(try await ctx.workspace(d, "Corner \(k)", tree: [])) }
      // A red page (its top and theme color): the chain's cover over the card is red when it lands there.
      trees.append(try await ctx.workspace(d, "Corner page", tree: [("corner page", [])], urls: [try ctx.fixture("/theme/red.html")]))
      let list = WorkspaceRing.workspaces(in: app.library, showing: app.currentWorkspace)
      let spaces = try trees.map { tree in try ctx.unwrap(list.first { $0.id.uuidString == tree.ws }, "workspace \(tree.ws)") }
      let indices = spaces.compactMap { list.firstIndex(of: $0) }
      guard indices == Array(indices[0]..<(indices[0] + spaces.count)) else { try ctx.skip("fixture workspaces aren't side by side") }
      // Shown once, so its own colors (red) are what the cover takes; set too, in case the page's sampling hasn't come.
      let red = try ctx.unwrap(spaces[3].tabs.first, "red page")
      app.actions.goToTab(red)
      _ = try await ctx.readyBrowser(d, w, red.id.uuidString, fixtureReady: false)
      try await self.windowAtRest(ctx, "red page settled", in: w)
      let redColor = try ctx.unwrap(RGBA(hex: "FF0000"), "red")
      red.liveState.pageTopColor = redColor
      red.liveState.themeColor = redColor
      await d.e2eSelectWorkspace(id: trees[0].ws)
      try await ctx.waitUntil("first workspace shown", timeout: 5) { app.currentWorkspace === spaces[0] && app.displayedPrimaryTab == nil }
      try await self.windowAtRest(ctx, "first workspace settled", in: w)

      // The main card: the widest page card shown.
      @MainActor func cards(in view: NSView) -> [PageCard] {
        view.subviews.flatMap { sub in (sub as? PageCard).map { [$0] } ?? cards(in: sub) }
      }
      let card = try ctx.unwrap(cards(in: try ctx.unwrap(w.contentView, "content")).filter { !$0.isHiddenOrHasHiddenAncestor }
        .max { $0.bounds.width < $1.bounds.width }, "main page card")
      // Just inside the card's top-left and bottom-left corners (outside their curve: what's behind the card shows), and
      // well inside the card.
      // Beside them, just outside the card: the frame the corners show, in the same capture. A swipe's blend takes the
      // frame toward the arriving workspace's colors, so mid-chain it isn't the frame from before.
      let corners = [NSPoint(x: 1.5, y: 1.5), NSPoint(x: 1.5, y: card.bounds.height - 1.5)]
      let beside = corners.map { NSPoint(x: -3, y: $0.y) }
      let middle = NSPoint(x: card.bounds.midX, y: card.bounds.height * 0.75)
      @MainActor func look() throws -> (corners: [WindowServerCapture.Pixel], frame: [WindowServerCapture.Pixel],
                                        middle: WindowServerCapture.Pixel) {
        let image = try ctx.unwrap(E2ECapture.windowImage(w), "window capture")
        let at = try corners.map { try ctx.unwrap(E2ECapture.pixel(in: card, at: $0, image: image), "corner pixel") }
        let frame = try beside.map { try ctx.unwrap(E2ECapture.pixel(in: card, at: $0, image: image), "frame pixel") }
        return (at, frame, try ctx.unwrap(E2ECapture.pixel(in: card, at: middle, image: image), "middle pixel"))
      }
      func near(_ a: WindowServerCapture.Pixel, _ b: WindowServerCapture.Pixel) -> Bool {
        abs(a.r - b.r) <= 6 && abs(a.g - b.g) <= 6 && abs(a.b - b.b) <= 6
      }
      typealias Look = (corners: [WindowServerCapture.Pixel], frame: [WindowServerCapture.Pixel], middle: WindowServerCapture.Pixel)
      func alike(_ a: Look, _ b: Look) -> Bool { zip(a.corners, b.corners).allSatisfy(near) && near(a.middle, b.middle) }
      // A change's look once it's on screen. Right after one, a window capture can show the window's next frame before the
      // screen does, and then the frame before it again: this waits for the captures to move off `from` and give three
      // reads alike in a row, then checks those. Still `from` after a second, it's what the check gets.
      @MainActor func settledLook(movedFrom from: Look) async throws -> Look {
        var run: [Look] = []
        _ = await ctx.poll(timeout: 1) {
          guard let now = try? look() else { return false }
          if alike(now, from) || run.last.map({ !alike($0, now) }) == true { run = [] }
          if !alike(now, from) { run.append(now) }
          return run.count >= 3
        }
        return try run.count >= 3 ? run[run.count - 1] : look()
      }
      let before = try look()
      _ = ctx.capture(w, "corners-before")

      // Toward the next workspace (back: the one before).
      @MainActor func flick(back: Bool = false) async throws {
        let sign: CGFloat = back ? 1 : -1
        let token = try ctx.unwrap(row.debugBeginSwipe(), "swipe")
        for step in 1...6 {
          row.debugSwipe(token, amount: sign * 0.1 * CGFloat(step))
          await ctx.sleep(0.016)
        }
        row.debugSwipe(token, amount: sign * 0.6, ended: true)
        await ctx.sleep(0.016)
        row.debugSwipe(token, amount: sign * 0.75)
      }
      // Each new flick lands the one still settling: 0 → 1 (held from here) → 2, all New Pages.
      try await flick()
      try await flick()
      try await flick()
      ctx.expect(app.presentationHold != nil, "the chain holds the panes")
      try ctx.require(app.currentWorkspace === spaces[2], "the chain landed on the third New Page", "\(String(describing: app.currentWorkspace?.title))")
      try await self.waitViewAtRest(ctx, "new-page cover painted", timeout: 1, interval: 0.02, consecutiveReads: 2) { card }
      let onNewPage = try look()
      _ = ctx.capture(w, "corners-chain-new-page")
      ctx.expect(zip(onNewPage.corners, onNewPage.frame).allSatisfy(near),
                 "on a New Page the card's corners stay rounded: the frame beside them shows there (\(onNewPage.frame) → \(onNewPage.corners))")
      ctx.expect(near(onNewPage.middle, before.middle), "on a New Page the backdrop keeps its color (\(before.middle) → \(onNewPage.middle))")

      // On to the page: the cover hides the New Page still held, in the card's corners.
      try await flick()
      try ctx.require(app.currentWorkspace === spaces[3] && app.presentationHold != nil, "the held chain landed on the page",
                      "\(String(describing: app.currentWorkspace?.title))")
      try await self.waitViewAtRest(ctx, "red-page cover painted", timeout: 1, interval: 0.02, consecutiveReads: 2) { card }
      let onPage = try look()
      _ = ctx.capture(w, "corners-chain-page")
      ctx.expect(onPage.middle.r > 200 && onPage.middle.g < 60 && onPage.middle.b < 60, "on the red page the cover hides the New Page held (\(onPage.middle))")
      ctx.expect(zip(onPage.corners, onPage.frame).allSatisfy(near),
                 "the cover keeps the card's rounded corners: the frame beside them shows there (\(onPage.frame) → \(onPage.corners))")
      try await ctx.waitUntil("the chain settles", timeout: 5) { app.presentationHold == nil }
      try await ctx.waitUntil("handed off", timeout: 3) { !row.swipe.isActive }
      try await self.windowAtRest(ctx, "forward chain settled", in: w)

      // Back onto New Pages, the other way: the cover over the New Page held is New Page's backdrop.
      // As on the way there: each flick lands the one before, the last still settling.
      try await flick(back: true)
      try await flick(back: true)
      try await flick(back: true)
      try ctx.require(spaces[0..<3].contains { $0 === app.currentWorkspace } && app.presentationHold != nil,
                      "the chain back landed on a New Page", "\(String(describing: app.currentWorkspace?.title))")
      try await self.waitViewAtRest(ctx, "back cover painted", timeout: 1, interval: 0.02, consecutiveReads: 2) { card }
      let back = try look()
      ctx.expect(near(back.middle, before.middle) && zip(back.corners, back.frame).allSatisfy(near),
                 "back onto a New Page: its backdrop, in the card's rounded corners (\(back.corners), \(back.middle))")
      try await ctx.waitUntil("the chain back settles", timeout: 5) { app.presentationHold == nil }
      try await ctx.waitUntil("handed off back", timeout: 3) { !row.swipe.isActive }

      // A chain begun on the red page, landing on a New Page: the cover over the red page held is New Page's backdrop.
      // Held and landed as a caught swipe does (`switchCaught`): the swipes' own timing decides whether their first
      // landing shows before the hold begins.
      app.actions.goToWorkspace(spaces[3])
      try await ctx.waitUntil("the red page shown", timeout: 5) { app.displayedPrimaryTab === red }
      try await self.windowAtRest(ctx, "red page settled before hold", in: w)
      // The card's corners on the red page itself (its edge takes the page's color).
      let onRed = try look()
      app.holdPresentation()
      app.swipeLanding()
      app.actions.goToWorkspace(spaces[2])
      app.holdLanded()
      try ctx.require(app.currentWorkspace === spaces[2] && app.presentationHold != nil, "held, landed on a New Page")
      try await self.waitViewAtRest(ctx, "held new-page cover painted", timeout: 1, interval: 0.02, consecutiveReads: 2) { card }
      ctx.expect(app.displayedPrimaryTab === red, "the card holds the red page")
      let fromPage = try await settledLook(movedFrom: onRed)
      _ = ctx.capture(w, "corners-chain-page-to-new-page")
      ctx.expect(near(fromPage.middle, before.middle), "over the red page held, the cover is New Page's backdrop (\(before.middle) → \(fromPage.middle))")
      ctx.expect(zip(fromPage.corners, onRed.corners).allSatisfy(near), "and in the card's rounded corners (\(onRed.corners) → \(fromPage.corners))")
      app.releasePresentation(fade: true)
      try await ctx.waitUntil("the New Page shown", timeout: 5) { app.displayedPrimaryTab == nil }
      try await self.windowAtRest(ctx, "released new page settled", in: w)
      app.actions.goToWorkspace(spaces[3])
      try await ctx.waitUntil("the red page shown again", timeout: 5) { app.displayedPrimaryTab === red }
      try await self.windowAtRest(ctx, "red page settled again", in: w)

      // A click's or a key's switch back to a New Page (never held). Watched from just before it: until the New Page shows,
      // no frame has the card blank (all white, the red page's picture gone before the New Page is on screen), which the
      // engine did when the page was still shown to it as its view left the window. Once the switch has committed and the
      // window no longer shows the red page, the card is the New Page's, rounded, in its color, and stays so.
      let grid = (0..<5).flatMap { i in (0..<5).map { j in
        NSPoint(x: card.bounds.width * (0.1 + 0.2 * CGFloat(i)), y: card.bounds.height * (0.1 + 0.2 * CGFloat(j))) } }
      let stream: E2EWindowStream? = E2EWindowStream.isAvailable ? try? await E2EWindowStream.start(w, maxFrames: 300) : nil
      if let stream {
        ctx.onCleanup { _ = await stream.stop() }
        _ = await ctx.poll(timeout: 1) { stream.frameCount > 0 }
      }
      let switchedAt = ProcessInfo.processInfo.systemUptime
      app.actions.goToWorkspace(spaces[1])
      try await ctx.waitUntil("the switch commits the New Page", timeout: 3) {
        app.displayedPrimaryTab == nil && card.showsNewPageBackdrop
      }
      let lands = try await settledLook(movedFrom: onRed)
      for when in ["as it lands", "landed"] {
        if when == "landed" {
          _ = await ctx.poll(timeout: 0.6) {
            (try? look()).map { !zip($0.corners, before.corners).allSatisfy(near) || !near($0.middle, before.middle) } ?? false
          }
        }
        let now = when == "as it lands" ? lands : try look()
        ctx.expect(zip(now.corners, before.corners).allSatisfy(near) && near(now.middle, before.middle),
                   "a direct switch to a New Page, \(when): rounded, in its color (\(now.corners), \(now.middle))")
      }
      if let stream {
        var blank: [String] = [], watched = 0, sawNewPage = false
        for frame in await stream.stop() where frame.contentScale == 1 && frame.time >= switchedAt {
          watched += 1
          if let mid = E2ECapture.pixel(in: card, at: middle, image: frame.image), near(mid, before.middle) {
            sawNewPage = true
            break
          }
          let cells = grid.compactMap { E2ECapture.pixel(in: card, at: $0, image: frame.image) }
          if cells.count == grid.count, cells.allSatisfy({ $0.r >= 248 && $0.g >= 248 && $0.b >= 248 }) {
            blank.append(String(format: "+%.0f ms", (frame.time - switchedAt) * 1000))
          }
        }
        // Frames after the switch, up to one with the New Page: a stream that gave none would rule nothing out.
        ctx.expect(sawNewPage, "a direct switch to a New Page: its frames watched until it showed (\(watched) frames)")
        ctx.expect(blank.isEmpty, "a direct switch to a New Page: no blank frame before it shows (\(blank))")
      } else {
        ctx.log("no window stream (no Screen Recording): the switch's frames weren't checked")
      }
      try await checkSwipeBackdrops(ctx, app: app, window: w, card: card, empty: spaces[1], destination: spaces[0], web: red)
    }

    // The threshold switch ("Swipe between pages" off, Reduce Motion): the fluid swipe has its own spec below.
    s.test("workspace row: two fingers sideways on the sidebar switch one workspace over, and past the last the first", requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      WorkspaceRowController.thresholdSwipesForTests = true
      ctx.onCleanup { WorkspaceRowController.thresholdSwipesForTests = false }
      _ = try await ctx.workspace(d, "Row swipe A", tree: [("a1", [])])
      _ = try await ctx.workspace(d, "Row swipe B", tree: [("b1", [])])
      let list = WorkspaceRing.workspaces(in: app.library, showing: app.currentWorkspace)
      try ctx.require(list.count >= 3, "three workspaces or more", "\(list.count)")
      let sidebar = try ctx.unwrap(E2EViewFrames.frame("sidebar", in: w), "the sidebar")
      // Over the page list, below the title and its row.
      let point = NSPoint(x: sidebar.midX, y: sidebar.minY + sidebar.height * 0.25)
      // `E2EInput.scroll` writes the phase into the Quartz field, whose values differ from NSEvent.Phase's: Quartz
      // began 1, changed 2, ended 4 (NSEvent's .changed is 4, which Quartz reads as ended).
      let (began, changed, ended) = (NSEvent.Phase(rawValue: 1), NSEvent.Phase(rawValue: 2), NSEvent.Phase(rawValue: 4))
      @MainActor func index() -> Int? { app.currentWorkspace.flatMap { list.firstIndex(of: $0) } }
      @MainActor func swipe(dx: CGFloat, dy: CGFloat = 0, expectSwitch: Bool = true) async throws {
        let before = index()
        E2EInput.scroll(dx: dx, dy: dy, at: point, in: w, phase: began)
        for _ in 0..<14 {
          await ctx.sleep(0.012)
          E2EInput.scroll(dx: dx, dy: dy, at: point, in: w, phase: changed)
        }
        E2EInput.scroll(dx: 0, dy: 0, at: point, in: w, phase: ended)
        for (i, m) in [Int64(1), 2, 2, 2, 3].enumerated() {
          await ctx.sleep(0.016)
          E2EInput.scroll(dx: dx * (i < 4 ? 1.5 : 0), dy: dy, at: point, in: w, momentum: m)
        }
        if expectSwitch {
          _ = await ctx.poll(timeout: 1.5) { index() != before }
          try await self.sidebarAtRest(ctx, "threshold swipe settled", in: w)
        } else {
          _ = await ctx.poll(timeout: 0.5) { index() != before }
        }
      }

      // From the second-to-last: one step toward the end (whichever sign the platform gives it), once.
      await d.e2eSelectWorkspace(id: list[list.count - 2].id.uuidString)
      try await ctx.waitUntil("second-to-last", timeout: 3) { index() == list.count - 2 }
      try await swipe(dx: -6)
      let afterLeft = index()
      await d.e2eSelectWorkspace(id: list[list.count - 2].id.uuidString)
      try await ctx.waitUntil("second-to-last again", timeout: 3) { index() == list.count - 2 }
      try await swipe(dx: 6)
      let afterRight = index()
      ctx.log("swipe dx −6 → \(String(describing: afterLeft)), +6 → \(String(describing: afterRight)) from \(list.count - 2)")
      ctx.expect(Set([afterLeft, afterRight]) == Set([list.count - 1, list.count - 3]),
                 "each swipe moves exactly one workspace over, the two directions opposite")
      // At the end: the swipe past it goes round to the first, as ⌘↓ does and the bottom bar shows.
      let towardEnd: CGFloat = afterLeft == list.count - 1 ? -6 : 6
      await d.e2eSelectWorkspace(id: list[list.count - 1].id.uuidString)
      try await ctx.waitUntil("the last", timeout: 3) { index() == list.count - 1 }
      try await swipe(dx: towardEnd)
      ctx.expect(index() == 0, "past the last: the first", "\(String(describing: index()))")
      // A vertical scroll is no swipe.
      try await swipe(dx: 0.3, dy: -8, expectSwitch: false)
      ctx.expect(index() == 0, "a vertical scroll switches nothing")
    }

    // A sideways swipe that begins over the page is the page's, in every sidebar layout, and it never lands a sidebar
    // swipe still settling (a page swipe right after a sidebar flick switched workspace "from the page"). Hidden, the
    // sidebar's frame is past the window's edge (it once stayed where the sidebar had been).
    s.test("workspace row: a swipe that begins over the page never switches workspace, in any layout, nor lands a sidebar swipe still settling",
           requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      try workspaceRowOn(ctx, app)
      guard WorkspaceRowController.fluidSwipes else { try ctx.skip("the fluid swipe is off here (\"Swipe between pages\" off, or Reduce Motion)") }
      _ = try await ctx.workspace(d, "Page swipe A", tree: [("a1", [])])
      _ = try await ctx.workspace(d, "Page swipe B", tree: [("b1", [])])
      let list = WorkspaceRing.workspaces(in: app.library, showing: app.currentWorkspace)
      try ctx.require(list.count >= 3, "three workspaces or more", "\(list.count)")
      let original = w.frame
      ctx.onCleanup {
        if w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
        if app.focus.focusMode { app.setFocusMode(false) }
        w.setFrame(original, display: true)
      }
      @MainActor func index() -> Int? { app.currentWorkspace.flatMap { list.firstIndex(of: $0) } }
      @MainActor func pageCenter() -> NSPoint {
        let content = w.contentView?.bounds ?? .zero
        let edge = app.layout.showLeftPanel ? max(0, app.sidebar.frameInWindow?.maxX ?? 0) : 0
        return NSPoint(x: (edge + content.width) / 2, y: content.height / 2)
      }
      @MainActor func middle() async throws {
        await d.e2eSelectWorkspace(id: list[1].id.uuidString)
        try await ctx.waitUntil("on the second workspace", timeout: 3) { index() == 1 }
        try await self.sidebarAtRest(ctx, "on second workspace", in: w)
      }
      @MainActor func check(_ name: String) async throws {
        try await middle()
        let p = pageCenter()
        let frame = app.sidebar.frameInWindow
        ctx.log("\(name): sidebar \(String(describing: frame)) shown \(app.layout.showLeftPanel) page center \(p)")
        if !app.layout.showLeftPanel {
          ctx.expect((frame?.maxX ?? 0) <= 0, "\(name): the hidden sidebar's frame is past the window's edge (\(String(describing: frame)))")
        }
        for dx: CGFloat in [-6, -6, 6] {
          await workspaceSwipeGesture(ctx, w, at: p, dx: Array(repeating: dx, count: 14), gap: 0.012)
          _ = await ctx.poll(timeout: 0.5) { index() != 1 }
          if row.swipe.isActive { _ = await ctx.poll(timeout: 1) { !row.swipe.isActive } }
          ctx.expect(index() == 1, "\(name): a swipe (dx \(dx)) over the page switches no workspace")
          if index() != 1 { try await middle() }
        }
      }
      @MainActor func toggleFullScreenAndWait(entering: Bool) async throws {
        var completed = false
        let name = entering ? NSWindow.didEnterFullScreenNotification : NSWindow.didExitFullScreenNotification
        let token = NotificationCenter.default.addObserver(forName: name, object: w, queue: .main) { _ in
          MainActor.assumeIsolated { completed = true }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        w.toggleFullScreen(nil)
        try await ctx.waitUntil(entering ? "entered full screen" : "exited full screen", timeout: 6) {
          completed && w.styleMask.contains(.fullScreen) == entering
        }
        await settleWindowLayers(ctx, in: w)
      }
      try await check("docked")
      app.setLeftPanel(showing: false, floating: false)
      try await self.windowAtRest(ctx, "sidebar hidden", in: w)
      try await check("hidden")
      app.setLeftPanel(showing: true, floating: true)
      try await self.windowAtRest(ctx, "floating shown", in: w)
      try await check("floating shown")
      app.setLeftPanel(showing: false, floating: true)
      try await self.windowAtRest(ctx, "floating hidden", in: w)
      try await check("floating hidden")
      app.setLeftPanel(showing: true, floating: false)
      try await self.windowAtRest(ctx, "sidebar docked", in: w)
      app.setFocusMode(true)
      try await ctx.waitUntil("focus mode on", timeout: 3) { app.focus.focusMode }
      try await self.windowAtRest(ctx, "focus mode on settled", in: w)
      try await check("focus mode")
      app.setFocusMode(false)
      try await ctx.waitUntil("focus mode off", timeout: 3) { !app.focus.focusMode }
      try await self.windowAtRest(ctx, "focus mode off settled", in: w)
      if let screen = w.screen?.visibleFrame {
        w.setFrame(screen, display: true)
        try await self.windowAtRest(ctx, "wide window settled", in: w)
        try await check("wide window")
        w.setFrame(NSRect(x: screen.minX + 40, y: screen.minY + 40, width: 1000, height: 700), display: true)
        try await self.windowAtRest(ctx, "1000 pt window settled", in: w)
        try await check("1000 pt window")
      }
      w.setFrame(original, display: true)
      try await self.windowAtRest(ctx, "original frame settled", in: w)
      try await toggleFullScreenAndWait(entering: true)
      try await check("full screen")
      try await toggleFullScreenAndWait(entering: false)

      // A sidebar flick toward the next workspace, then at once a swipe back over the page: the page's swipe leaves
      // the settling one alone, which lands on its own, once.
      try await middle()
      let sidebar = try ctx.unwrap(E2EViewFrames.frame("sidebar", in: w), "the sidebar")
      let onList = NSPoint(x: sidebar.midX, y: sidebar.minY + sidebar.height * 0.25)
      let switches = app.library.workspaceSwitchCount
      await workspaceSwipeGesture(ctx, w, at: onList, dx: Array(repeating: -20, count: 6), gap: 0.008)
      try ctx.require(row.swipe.isActive, "the flick is settling", "no swipe on screen")
      let p = pageCenter()
      E2EInput.scroll(dx: 6, dy: 0, at: p, in: w, phase: NSEvent.Phase(rawValue: 1))
      // Posted events arrive on the next turns of the run loop; the spring takes a third of a second to land.
      await ctx.sleep(0.04)  // let posted began event arrive while the sidebar spring is still mid-flight.
      ctx.expect(row.swipe.isActive && index() == 1,
                 "a swipe beginning over the page doesn't land the settling sidebar swipe (now on \(String(describing: index())))")
      await workspaceSwipeGesture(ctx, w, at: p, dx: Array(repeating: 6, count: 13), gap: 0.012, began: false)
      try await ctx.waitUntil("the sidebar swipe lands on its own", timeout: 3) { !row.swipe.isActive }
      ctx.expect(index() == 2, "the sidebar flick landed where it was going (\(String(describing: index())))")
      ctx.expect(app.library.workspaceSwitchCount == switches + 1, "one switch, the flick's")
    }

    s.test("workspace row: a new swipe keeps its moves and lift across momentum and preview handoff",
           requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      try workspaceRowOn(ctx, app)
      guard WorkspaceRowController.fluidSwipes else { try ctx.skip("the fluid swipe is off here") }
      let a = try await ctx.workspace(d, "Projects", tree: [("Plans", []), ("Notes", [])])
      let b = try await ctx.workspace(d, "Reading", tree: [("Library", []), ("Articles", [])])
      if E2EShots.enabled, let retina = NSScreen.screens.first(where: { $0.backingScaleFactor == 2 }) {
        let original = w.frame
        ctx.onCleanup { w.setFrame(original, display: true) }
        w.setFrameOrigin(retina.visibleFrame.origin)
        try await ctx.waitUntil("on the Retina screen", timeout: 3) { w.backingScaleFactor == 2 }
      }
      let sidebar = try ctx.unwrap(E2EViewFrames.frame("sidebar", in: w), "the sidebar")
      let point = NSPoint(x: sidebar.midX, y: sidebar.minY + sidebar.height * 0.25)
      let scheme = app.preferences.colorScheme
      defer {
        if E2EShots.enabled {
          app.preferences.colorScheme = scheme
          app.updatePalette()
        }
      }
      let looks: [(String, ColorSchemeSetting?)] = E2EShots.enabled ? [("light", .light), ("dark", .dark)] : [("current", nil)]
      for (look, color) in looks {
        if let color {
          app.preferences.colorScheme = color
          app.updatePalette()
          try await self.waitAppearance(ctx, in: w, dark: color == .dark)
        }
        await d.e2eSelectWorkspace(id: a.ws)
        try await ctx.waitUntil("on workspace a", timeout: 3) { app.currentWorkspace?.id.uuidString == a.ws }
        try await self.sidebarAtRest(ctx, "workspace a settled", in: w)
        let pitch = row.swipe.pitch
        // Quartz: fingers begin, move and end with 1, 2 and 4. Momentum begins and ends with 1 and 3.
        @MainActor func packet(_ distance: CGFloat, phase: UInt = 0, momentum: Int64? = nil) {
          E2EInput.scroll(dx: distance * pitch, dy: 0, at: point, in: w, phase: NSEvent.Phase(rawValue: phase), momentum: momentum)
        }
        packet(-0.65, phase: 1)
        packet(0, phase: 4)
        packet(-0.1, momentum: 1)
        try await ctx.waitUntil("the first swipe landed", timeout: 3) {
          !row.swipe.isActive && app.currentWorkspace?.id.uuidString == b.ws
        }
        let switches = app.library.workspaceSwitchCount
        packet(0.3, phase: 1)
        packet(0, momentum: 3)
        _ = await ctx.poll(timeout: 1) { abs(row.swipe.offset - 0.3 * pitch) < 1 }
        _ = await ctx.poll(timeout: 0.45) { abs(row.swipe.offset - 0.3 * pitch) >= 1 }
        ctx.expect(abs(row.swipe.offset - 0.3 * pitch) < 1, "old momentum leaves the new fingers where they are")
        if E2EShots.enabled { ctx.capture(w, "swipe-held-\(look)") }
        packet(0.35, phase: 2)
        packet(0, phase: 4)
        try await ctx.waitUntil("the reversal lands", timeout: 3) { !row.swipe.isActive && row.swipe.view?.isCovered == false }
        if E2EShots.enabled { ctx.capture(w, "swipe-lifted-\(look)") }
        ctx.expect(app.currentWorkspace?.id.uuidString == a.ws && app.library.workspaceSwitchCount == switches + 1,
                   "the reversal follows the fingers and lands once")
        packet(-0.65, phase: 1)
        packet(0.8, momentum: 1)
        packet(0, momentum: 3)
        try await ctx.waitUntil("the next swipe lands", timeout: 3) {
          !row.swipe.isActive && app.currentWorkspace?.id.uuidString == b.ws
        }
        ctx.expect(app.library.workspaceSwitchCount == switches + 2 && app.presentationHold == nil,
                   "momentum without a separate lift settles the next swipe without moving it")

        // Start during the preview handoff, both with its target still selected and after another switch.
        let reading = try ctx.unwrap(app.currentWorkspace, "Reading")
        for switched in [false, true] {
          let token = try ctx.unwrap(row.debugBeginSwipe(), "swipe back")
          row.debugSwipe(token, amount: 1, complete: true)
          try ctx.require(row.swipe.handoff != nil && app.currentWorkspace?.id.uuidString == a.ws, "handoff in progress")
          if switched { app.actions.goToWorkspace(reading) }
          let count = app.library.workspaceSwitchCount
          let direction: CGFloat = switched ? 1 : -1
          let name = switched ? "abandoned" : "handoff"
          // Deliver the first packet synchronously, before the handoff task can finish.
          E2EInput.scroll(dx: direction * 0.3 * pitch, dy: 0, at: point, in: w, phase: NSEvent.Phase(rawValue: 1), via: .send)
          try ctx.require(row.swipe.handoff == nil && abs(row.swipe.offset - direction * 0.3 * pitch) < 1,
                          "the first packet interrupts the preview (\(name))")
          packet(direction * 0.35, phase: 2)
          packet(0, phase: 4)
          let landed = await ctx.poll(timeout: 3) { !row.swipe.isActive && row.swipe.view?.isCovered == false }
          ctx.log("\(look) \(name): offset \(row.swipe.offset / pitch), active \(row.swipe.isActive)")
          if E2EShots.enabled { ctx.capture(w, "swipe-\(name)-\(look)") }
          try ctx.require(landed && app.currentWorkspace?.id.uuidString == (switched ? a.ws : b.ws)
                          && app.library.workspaceSwitchCount == count + 1 && app.presentationHold == nil,
                          "the rest of the swipe and its lift still reach the column (\(name))")
        }
      }
    }

    // The fluid swipe: a sidebar swipe still sliding is caught where it is, not landed at once.
    // Caught on its way, it switches to where it was going with the column staying put: a swipe back returns, and a
    // quick second flick goes one further. Posted scrolls drive Dew's own tracker, as a trackpad's do.
    s.test("workspace row: a sidebar swipe still sliding is caught where it is: a swipe back returns, a quick second flick goes one further",
           requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      try workspaceRowOn(ctx, app)
      guard WorkspaceRowController.fluidSwipes else { try ctx.skip("the fluid swipe is off here (\"Swipe between pages\" off, or Reduce Motion)") }
      _ = try await ctx.workspace(d, "Catch A", tree: [("ca", [])])
      _ = try await ctx.workspace(d, "Catch B", tree: [("cb", [])])
      let list = WorkspaceRing.workspaces(in: app.library, showing: app.currentWorkspace)
      try ctx.require(list.count >= 3, "three workspaces or more", "\(list.count)")
      @MainActor func index() -> Int? { app.currentWorkspace.flatMap { list.firstIndex(of: $0) } }
      let sidebar = try ctx.unwrap(E2EViewFrames.frame("sidebar", in: w), "the sidebar")
      let onList = NSPoint(x: sidebar.midX, y: sidebar.minY + sidebar.height * 0.25)
      @MainActor func first() async throws {
        await d.e2eSelectWorkspace(id: list[0].id.uuidString)
        try await ctx.waitUntil("on the first workspace", timeout: 3) { index() == 0 }
        try await self.sidebarAtRest(ctx, "first workspace settled", in: w)
      }
      @MainActor func flick() async { await workspaceSwipeGesture(ctx, w, at: onList, dx: Array(repeating: -20, count: 6), gap: 0.008) }
      @MainActor func landed(_ what: String) async throws {
        try await ctx.waitUntil(what, timeout: 3) { !row.swipe.isActive && row.swipe.view?.isCovered == false }
      }

      // Forward, then a swipe back before it lands: caught where it is, carried back.
      try await first()
      await flick()
      try ctx.require(row.swipe.isActive, "the flick is settling", "no swipe on screen")
      // It catches once it's sideways (its first packet past the recognizer's slop), not on the fingers' touch.
      E2EInput.scroll(dx: 0, dy: 0, at: onList, in: w, phase: NSEvent.Phase(rawValue: 1))
      await ctx.sleep(0.016)  // one-frame gap between began touch and reversal packets.
      for _ in 0..<3 {
        E2EInput.scroll(dx: 3, dy: 0, at: onList, in: w, phase: NSEvent.Phase(rawValue: 2), via: .send)
      }
      await ctx.sleep(0.04)  // let catch settle while reversal gesture is active.
      let caught = try ctx.unwrap(row.debugLastCatch, "the gesture caught the settling swipe")
      ctx.log("caught at \(caught.before / row.swipe.pitch) of a workspace, going \(caught.heading); then \(caught.after / row.swipe.pitch) from \(String(describing: index()))")
      ctx.expect(caught.heading == -1 && index() == 1, "caught on its way to the next workspace, it switched there")
      ctx.expect(abs(caught.after - row.swipe.pitch - caught.before) < 1,
                 "caught where it was: the column didn't move on screen (\(caught.before) → \(caught.after - row.swipe.pitch))")
      ctx.expect(row.swipe.isActive, "still on screen, following the fingers")
      ctx.expect(abs(row.swipe.offset - caught.after - 9) < 1, "the reversal includes the two packets before lock")
      // The column's neighbors are the new workspace's: the one it came from waits on its left (the AppKit app placed
      // the old workspace's neighbors there).
      ctx.expect(row.swipe.view?.debugPreviewID(at: -1) == list[0].id,
                 "the workspace the swipe came from waits on the column's left (\(String(describing: row.swipe.view?.debugPreviewID(at: -1))))")
      await workspaceSwipeGesture(ctx, w, at: onList, dx: Array(repeating: 12, count: 7), gap: 0.016, began: false)
      try await landed("the caught swipe lands")
      ctx.expect(index() == 0, "swiped back from where it was caught, it lands where it began (\(String(describing: index())))")

      // Two quick flicks: two workspaces on.
      try await first()
      await flick()
      await flick()
      try await landed("the second flick lands")
      ctx.expect(index() == 2, "two quick flicks go two workspaces on (\(String(describing: index())))")

      // One flick on its own, and a slow short drag that goes back.
      try await first()
      await flick()
      try await landed("a single flick lands")
      ctx.expect(index() == 1, "a flick goes one workspace on")
      await workspaceSwipeGesture(ctx, w, at: onList, dx: Array(repeating: 3, count: 20), gap: 0.016)
      try await landed("a slow short drag settles")
      ctx.expect(index() == 1, "a slow short drag goes back where it began")

      // Only a sideways gesture catches it: a wheel's tick, a touch that lifts without moving, or a vertical scroll on the
      // sidebar during a settle leaves it to land where it was going (a wheel tick froze it mid-way, under the panes'
      // cover; a touch reversed a small flick). Quartz phases: may begin 128, canceled 8.
      for what in ["a wheel's tick", "a touch", "a vertical scroll"] {
        try await first()
        await flick()
        try ctx.require(row.swipe.isActive, "\(what): the flick is settling", "no swipe on screen")
        switch what {
        case "a wheel's tick":
          E2EInput.scroll(dx: 0, dy: -10, at: onList, in: w, precise: false)
        case "a touch":
          E2EInput.scroll(dx: 0, dy: 0, at: onList, in: w, phase: NSEvent.Phase(rawValue: 128))
          await ctx.sleep(0.03)  // brief touch duration before cancel packet.
          E2EInput.scroll(dx: 0, dy: 0, at: onList, in: w, phase: NSEvent.Phase(rawValue: 8))
        default:
          await workspaceSwipeGesture(ctx, w, at: onList, dx: Array(repeating: 0.5, count: 6), dy: -8, gap: 0.012)
        }
        try await ctx.waitUntil("\(what): the flick lands", timeout: 2) { !row.swipe.isActive && row.swipe.view?.isCovered == false }
        ctx.expect(index() == 1, "\(what) during a settle: the flick lands where it was going (on \(String(describing: index())))")
        ctx.expect(app.presentationHold == nil, "\(what): the panes aren't left under the chain's cover")
      }
    }

    // The row draws a dragged tile at its projected place, so that place is what's under the pointer on release
    // (else a release on the dragged tile's own placeholder is ignored, and the tile goes back).
    s.test("workspace row: a tile dragged onto its neighbor's far half stays there when it's let go (the list's lower half, the grid's right half)", requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      for i in 0..<max(0, 3 - WorkspaceRowSlots.regular(app).count) { _ = try await ctx.workspace(d, "Move \(i)", tree: [("m\(i)", [])]) }
      let before = WorkspaceRowSlots.regular(app)
      await d.e2eSelectWorkspace(id: before[0].id.uuidString)
      try await ctx.waitUntil("on the first workspace", timeout: 3) { app.currentWorkspace === before[0] }
      ctx.onCleanup { app.actions.moveWorkspace(before[0], relativeTo: before[1], isAbove: true) }
      // The list (the default), then the grid.
      for look in ["list", "grid"] {
        if look == "grid" {
          app.actions.moveWorkspace(before[0], relativeTo: before[1], isAbove: true)
          workspaceRowGrid(ctx, row)
        }
        try await ctx.waitUntil("\(look): the first two in their order", timeout: 3) {
          WorkspaceRowSlots.regular(app).prefix(2).map(\.id) == [before[0].id, before[1].id]
        }
        try await self.sidebarAtRest(ctx, "\(look): order settled", in: w)
        row.iconClicked()
        try await ctx.waitUntil("\(look): the row opens", timeout: 4) { row.isInteractive }
        try await self.sidebarAtRest(ctx, "\(look): row open settled", in: w)
        let first = try ctx.unwrap(rowTile(d, before[0].id.uuidString), "\(look): the first tile")
        let second = try ctx.unwrap(rowTile(d, before[1].id.uuidString), "\(look): the second tile")
        let from = NSPoint(x: first.midX, y: first.midY)
        // Onto the second's far half: the order becomes second, first, and the first's placeholder is under the pointer.
        // The list's lines are stacked: its lower half, the pointer by the name (left of the middle). The grid's tiles
        // sit side by side: its right half.
        let to = look == "list"
          ? NSPoint(x: second.minX + second.width * 0.2, y: second.minY + second.height * 0.2)
          : NSPoint(x: second.minX + second.width * 0.8, y: second.midY)
        await E2EInput.dragPath([from, NSPoint(x: from.x + 16, y: from.y), to], in: w, duration: 0.7, holdAtEnd: 0.3)
        try await ctx.waitUntil("\(look): the first workspace is now second", timeout: 3) {
          WorkspaceRowSlots.regular(app).prefix(2).map(\.id) == [before[1].id, before[0].id]
        }
        ctx.expect(app.sidebar.workspaceDrag == nil, "\(look): the drag ended")
        if row.isVisible {
          row.iconClicked()
          try await ctx.waitUntil("\(look): the row closes", timeout: 4) { !row.isVisible }
        }
      }
    }

    // The list look (`WorkspaceRowLayout`, the default): a workspace a line, its icon and then its name, the chips the
    // row's width 6 pt in from every side; six lines in view, then they scroll. Captured light and dark.
    s.test("workspace row list: a line each, icon then name, the chips the row's width 6 pt in from the sides; six in view, then they scroll",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let layout = WorkspaceRowLayout.shared
      let wasList = layout.isList
      let (scheme, appearance) = (app.preferences.colorScheme, NSApp.appearance)
      ctx.onCleanup { app.preferences.colorScheme = scheme; NSApp.appearance = appearance }
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      // The switch is read at launch; flipped here, the row's height follows once its plan is asked again.
      layout.isList = true
      row.planChanged()
      ctx.onCleanup { layout.isList = wasList; row.planChanged() }
      let start = try ctx.unwrap(app.currentWorkspace, "a current workspace")
      ctx.onCleanup { app.actions.goToWorkspace(start) }
      // A single line (a fresh profile's one workspace) is shorter than the grid's line, and still opens.
      ctx.log("regular workspaces at the start: \(WorkspaceRowSlots.regular(app).count)")
      if WorkspaceRowSlots.regular(app).count == 1 {
        ctx.expectEqual(row.rowFrame.height, WorkspaceRowSlots.plan(app, width: row.rowFrame.width).height + (row.view?.pinnedHeight ?? 0),
                        "one line's height, over the gallery's")
        // The sidebar places the row's view at that height (as at a launch with the switch on) before it's opened.
        try await ctx.waitUntil("the row's view takes the line's height", timeout: 3) {
          abs((row.view?.frame.height ?? 0) - row.rowFrame.height) < 0.5
        }
        row.iconClicked()
        try await ctx.waitUntil("a one-line list opens", timeout: 4) { row.isInteractive }
        row.iconClicked()
        try await ctx.waitUntil("the one-line list closes", timeout: 4) { !row.isVisible }
      }
      let named: [(String, String)] = [("Playful Picasso", "🎨"), ("Side projects", "🔥"), ("YC", "🟧"), ("Work", "🧑‍💻"),
                                       ("Reading", "📖"), ("New stuff", "🆕"), ("Mischief", "😈"), ("Robots", "🤖"),
                                       ("Rabbit holes", "😵‍💫"), ("Garden", "🌿"), ("Tools", "🛠️")]
      for (i, (title, icon)) in named.enumerated() {
        let made = try await ctx.workspace(d, "List \(i)", tree: [("l\(i)", [])])
        ctx.onCleanup { await d.e2eDeleteWorkspace(id: made.ws) }
        let ws = try ctx.unwrap(WorkspaceRowSlots.regular(app).first { $0.id.uuidString == made.ws }, "workspace \(title)")
        app.actions.editWorkspace(ws, title: title, icon: icon)
      }
      let picasso = try ctx.unwrap(WorkspaceRowSlots.regular(app).first { $0.title == "Playful Picasso" }, "Playful Picasso")
      await d.e2eSelectWorkspace(id: picasso.id.uuidString)
      try await ctx.waitUntil("on Playful Picasso", timeout: 3) { app.currentWorkspace === picasso }
      try await self.sidebarAtRest(ctx, "on Playful Picasso", in: w)
      let plan = WorkspaceRowSlots.plan(app, width: row.rowFrame.width)
      ctx.log("list plan: \(plan.rows) lines of \(plan.allRows), width \(row.rowFrame.width)")
      ctx.expect(plan.isList && plan.rows == WorkspaceGridPlan.listMaximumRows && plan.scrolls, "six lines in view, more below")
      ctx.expectEqual(row.rowFrame.height, plan.height + (row.view?.pinnedHeight ?? 0), "the row is as tall as its lines and the one pinned under them")
      for look in ["light", "dark"] {
        app.preferences.colorScheme = look == "dark" ? .dark : .light
        NSApp.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua)
        try await self.waitAppearance(ctx, in: w, dark: look == "dark")
        row.iconClicked()
        try await ctx.waitUntil("the row opens (\(look))", timeout: 4) { row.isInteractive }
        try await self.sidebarAtRest(ctx, "row open (\(look))", in: w)
        _ = ctx.capture(w, "workspace-row-list-\(look)")
        if look == "light" {
          let frames = app.sidebar.dropFrames
          let flow = plan.cells.compactMap { frames.visibleWorkspaceFrame($0.id) }.filter { $0.height > WorkspaceRowSlots.cell - 1 }
          let rowFrame = try ctx.unwrap(row.rowFrameInWindow, "the row's frame")
          ctx.expect(flow.count >= 5, "at least five whole lines in view", "\(flow.count)")
          ctx.expect(flow.allSatisfy { abs($0.minX - rowFrame.minX - WorkspaceGridPlan.listEdge) < 0.5
            && abs(rowFrame.maxX - $0.maxX - WorkspaceGridPlan.listEdge) < 0.5 }, "every chip the row's width, 6 pt in", "\(flow) in \(rowFrame)")
          ctx.expect(abs((flow.map(\.minY).min() ?? 0) - rowFrame.minY - WorkspaceGridPlan.listEdge) < 0.5, "the first line 6 pt down")
        }
        row.iconClicked()
        try await ctx.waitUntil("the row closes (\(look))", timeout: 4) { !row.isVisible }
      }
    }

    // The smallest window (380 pt tall): the list ends above the sidebar's bottom row, its lines scrolling inside, and the
    // last line, current, opens wholly in view (six lines once hung past the window's bottom, the last out of reach).
    s.test("workspace row list: in the smallest window it ends above the bottom row, and the last line opens in view",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      let layout = WorkspaceRowLayout.shared
      let wasList = layout.isList
      layout.isList = true
      row.planChanged()
      ctx.onCleanup { layout.isList = wasList; row.planChanged() }
      let start = try ctx.unwrap(app.currentWorkspace, "a current workspace")
      ctx.onCleanup { app.actions.goToWorkspace(start) }
      for i in 0..<max(0, 9 - WorkspaceRowSlots.regular(app).count) {
        let made = try await ctx.workspace(d, "Short \(i)", tree: [("s\(i)", [])])
        ctx.onCleanup { await d.e2eDeleteWorkspace(id: made.ws) }
      }
      let size = w.contentLayoutRect.size
      ctx.onCleanup { w.setContentSize(size) }
      w.setContentSize(NSSize(width: size.width, height: Metrics.windowMinSize.height))
      let last = try ctx.unwrap(WorkspaceRowSlots.regular(app).last, "the last workspace")
      await d.e2eSelectWorkspace(id: last.id.uuidString)
      try await ctx.waitUntil("on the last workspace", timeout: 3) { app.currentWorkspace === last }
      try await self.windowAtRest(ctx, "small window settled", in: w)
      row.iconClicked()
      try await ctx.waitUntil("the row opens", timeout: 4) { row.isInteractive }
      try await self.sidebarAtRest(ctx, "small window row open", in: w)
      let view = try ctx.unwrap(row.view, "the row's view")
      let rowRect = view.convert(view.bounds, to: nil)
      let corner = try ctx.unwrap(E2EViewFrames.frame("sidebar.allWorkspaces", in: w), "All workspaces in the corner")
      let plan = WorkspaceRowSlots.plan(app, width: row.rowFrame.width)
      // Show gallery view's line, pinned under the ones that scroll.
      let pinned = view.pinnedHeight
      ctx.log("window \(w.contentLayoutRect.size), row \(rowRect), corner \(corner), the plan \(plan.height) pt, \(plan.allRows) lines, \(pinned) pt pinned")
      ctx.expect(rowRect.height - pinned < plan.height - 0.5, "the row shorter than its six lines", "\(rowRect.height) with \(pinned) pinned, of \(plan.height)")
      ctx.expect(rowRect.minY >= corner.maxY - 0.5, "the row ends above the bottom row", "\(rowRect) over \(corner)")
      let chip = try ctx.unwrap(rowTile(d, last.id.uuidString), "the last line")
      ctx.expect(chip.height >= WorkspaceGridPlan.listCell - 0.5 && chip.minY >= rowRect.minY + pinned - 0.5,
                 "the last line wholly in view", "\(chip) in \(rowRect)")
      row.iconClicked()
      try await ctx.waitUntil("the row closes", timeout: 4) { !row.isVisible }
    }

    // The list with ⌘ held: each line's number at its icon's bottom-left, clear of the name. Captured light and dark.
    s.test("workspace row list: with ⌘ held each line's number sits at its icon's bottom-left, clear of the name",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      let layout = WorkspaceRowLayout.shared
      let wasList = layout.isList
      layout.isList = true
      row.planChanged()
      ctx.onCleanup { layout.isList = wasList; row.planChanged() }
      let (scheme, appearance) = (app.preferences.colorScheme, NSApp.appearance)
      ctx.onCleanup { app.preferences.colorScheme = scheme; NSApp.appearance = appearance }
      ctx.onCleanup { E2EInput.modifierTransitions(.command, down: false, in: w) }
      let start = try ctx.unwrap(app.currentWorkspace, "a current workspace")
      ctx.onCleanup { app.actions.goToWorkspace(start) }
      let named: [(String, String)] = [("Home", "🏠"), ("Gaming rush", "🎮"), ("Reading", "📖"), ("Day starter", "☀️"),
                                       ("Side projects", "🔥"), ("Garden", "🌿")]
      for (i, (title, icon)) in named.enumerated() {
        let made = try await ctx.workspace(d, "Badge \(i)", tree: [("b\(i)", [])])
        ctx.onCleanup { await d.e2eDeleteWorkspace(id: made.ws) }
        let ws = try ctx.unwrap(WorkspaceRowSlots.regular(app).first { $0.id.uuidString == made.ws }, "workspace \(title)")
        app.actions.editWorkspace(ws, title: title, icon: icon)
      }
      let home = try ctx.unwrap(WorkspaceRowSlots.regular(app).first { $0.title == "Home" }, "Home")
      await d.e2eSelectWorkspace(id: home.id.uuidString)
      try await ctx.waitUntil("on Home", timeout: 3) { app.currentWorkspace === home }
      try await self.sidebarAtRest(ctx, "on Home", in: w)
      for look in ["light", "dark"] {
        app.preferences.colorScheme = look == "dark" ? .dark : .light
        NSApp.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua)
        try await self.waitAppearance(ctx, in: w, dark: look == "dark")
        E2EInput.modifierTransitions(.command, down: true, in: w)
        try await ctx.waitUntil("⌘ held (\(look)): the row out and numbered", timeout: 4) {
          row.isSettledIdle && app.sidebar.showWorkspaceNumbers
        }
        try await self.sidebarAtRest(ctx, "numbered row (\(look))", in: w)
        let view = try ctx.unwrap(row.view, "the row's view")
        @MainActor func tiles(_ v: NSView) -> [WorkspaceRowTile] { v.subviews.flatMap { ($0 as? WorkspaceRowTile).map { [$0] } ?? tiles($0) } }
        var checked = 0
        for tile in tiles(view) where tile.number != nil && !tile.inBottomBar {
          guard let badge = tile.subviews.compactMap({ $0 as? NumberBadge }).first, !badge.isHidden else { continue }
          let box = tile.iconBox
          ctx.expect(badge.frame.midX < box.midX && badge.frame.maxX <= box.maxX,
                     "\(look): \(tile.workspace.displayTitle)'s number at its icon's left", "\(badge.frame) on \(box)")
          checked += 1
        }
        ctx.expect(checked >= 5, "\(look): five numbered lines or more", "\(checked)")
        _ = ctx.capture(w, "workspace-row-list-numbers-\(look)")
        E2EInput.modifierTransitions(.command, down: false, in: w)
        try await ctx.waitUntil("let go (\(look)): the row and its numbers go", timeout: 3) {
          !row.isVisible && !app.sidebar.showWorkspaceNumbers
        }
      }
    }

    // The adaptive grid. Opened by the icon's own action, not a hover, so it runs with another app
    // in front.
    s.test("workspace row grid: many workspaces fill balanced rows 12 pt in from every side (no +, it's in the bottom bar), the current one's row scrolls into view",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      workspaceRowGrid(ctx, row)
      let start = try ctx.unwrap(app.currentWorkspace, "a current workspace")
      // Enough for more than three rows at up to seven across.
      // Gone again afterwards: other tests list the workspaces (Lazy Search's results).
      for i in 0..<max(0, 22 - WorkspaceRowSlots.regular(app).count) {
        let made = try await ctx.workspace(d, "Grid \(i)", tree: [("g\(i)", [])])
        ctx.onCleanup { await d.e2eDeleteWorkspace(id: made.ws) }
      }
      let first = try ctx.unwrap(WorkspaceRowSlots.regular(app).first, "a first workspace")
      await d.e2eSelectWorkspace(id: first.id.uuidString)
      try await ctx.waitUntil("on the first workspace", timeout: 3) { app.currentWorkspace === first }
      ctx.onCleanup { app.actions.goToWorkspace(start) }
      try await self.sidebarAtRest(ctx, "on first workspace", in: w)
      let plan = WorkspaceRowSlots.plan(app, width: row.rowFrame.width)
      ctx.log("grid plan: \(plan.rows) rows of \(plan.allRows), \(plan.columns) across, width \(row.rowFrame.width)")
      ctx.expect(!plan.isLine && plan.rows == 3 && plan.scrolls, "three rows of workspaces in view, more below")
      ctx.expectEqual(row.rowFrame.height, plan.height + (row.view?.pinnedHeight ?? 0), "the row is as tall as its rows and the line pinned under them")
      row.iconClicked()
      try await ctx.waitUntil("the row opens", timeout: 4) { row.isInteractive }
      try await self.sidebarAtRest(ctx, "grid row open", in: w)
      _ = ctx.capture(w, "workspace-row-grid")
      var frames = app.sidebar.dropFrames
      let flow = plan.cells.compactMap { frames.visibleWorkspaceFrame($0.id) }
      // The "+" isn't in the row (it's in the bottom bar), nor a workspace of Dew's own.
      let special = WorkspaceRowSlots.special(app)
      ctx.expect(special.allSatisfy { ws in !plan.cells.contains { $0.id == ws.id } }, "no special workspace in the row")
      ctx.expect(Set(flow.map { Int($0.minY.rounded()) }).count >= 3, "at least three rows of workspaces in view")
      ctx.expect(flow.indices.allSatisfy { i in flow.indices.allSatisfy { j in i == j || !flow[i].intersects(flow[j]) } }, "no two tiles share a slot")
      // The sides and the top match; the bottom is the next row's peek while they scroll.
      let rowFrame = try ctx.unwrap(row.rowFrameInWindow, "the row's frame")
      let edges = [(flow.map(\.minX).min() ?? 0) - rowFrame.minX, rowFrame.maxX - (flow.map(\.maxX).max() ?? 0),
                   (flow.map(\.minY).min() ?? 0) - rowFrame.minY]
      ctx.log("row \(rowFrame), left / right / top \(edges)")
      ctx.expect(edges.allSatisfy { abs($0 - WorkspaceGridPlan.edge) < 0.5 }, "the tiles 12 pt in from the sides and the top", "\(edges)")
      let rowTops = Set(flow.map { Int($0.minY.rounded()) }).sorted()
      ctx.expect(zip(rowTops, rowTops.dropFirst()).allSatisfy { $1 - $0 == Int(WorkspaceGridPlan.rowPitch) }, "rows 18 pt apart", "\(rowTops)")
      // In the bottom bar: the current workspace and two each way, evenly apart from the box to the "+", on one line.
      let all = try ctx.unwrap(E2EViewFrames.frame("sidebar.allWorkspaces", in: w), "the picker's button")
      let create = try ctx.unwrap(E2EViewFrames.frame("sidebar.create", in: w), "the \"+\"")
      let around = WorkspaceRing.around(app.currentWorkspace, in: app.library)
      ctx.expectEqual(around.count, 5, "the current workspace and two each way")
      var last5 = all
      let step = (create.midX - all.midX) / 6
      for (_, ws) in around.sorted(by: { $0.key < $1.key }) {
        let button = try ctx.unwrap(E2EViewFrames.frame("sidebar.bottomWorkspace.\(ws.id.uuidString)", in: w), ws.displayTitle)
        ctx.expect(abs(button.midX - last5.midX - step) <= 1.01, "\(ws.displayTitle) one even step on", "\(last5) \(button) step \(step)")
        ctx.expect(abs(all.midY - button.midY) < 0.5 && abs(create.midY - button.midY) < 0.5, "one line")
        ctx.expect(frames.bottomBarWorkspaces[ws.id] != nil, "\(ws.displayTitle) takes dropped pages")
        // Its tile matches the row's, centered in its cell.
        let tile = try ctx.unwrap(E2EViewFrames.frame("sidebar.bottomWorkspace.tile.\(ws.id.uuidString)", in: w), "its tile")
        let rowTile = try ctx.unwrap(flow.first, "a tile in the row")
        ctx.expect(abs(tile.width - rowTile.width) < 0.5 && abs(tile.height - rowTile.height) < 0.5,
                   "\(ws.displayTitle)'s tile is the row's tiles' size", "\(tile.size) vs \(rowTile.size)")
        // The 35 pt cell leaves 3.5 pt on each side of the 28 pt tile: whole pixels on a Retina screen, but a 1x one
        // (a test Mac's) puts the tile on a whole point, 3 on one side and 4 on the other. Within half a pixel, then.
        let scale = w.backingScaleFactor
        let offCenter = (x: tile.midX - button.midX, y: tile.midY - button.midY)
        ctx.expect(abs(offCenter.x) <= 0.5 / scale + 0.01 && abs(offCenter.y) <= 0.5 / scale + 0.01,
                   "centered in its cell (within half a pixel)", "\(offCenter) at \(scale)x")
        last5 = button
      }
      // The last workspace's row is below the rows in view; with it current, the row opens scrolled to it.
      let last = try ctx.unwrap(WorkspaceRowSlots.regular(app).last, "a last workspace")
      ctx.expect((frames.visibleWorkspaceFrame(last.id)?.height ?? 0) < WorkspaceRowSlots.cell - 1, "the last workspace's row starts out of view")
      row.iconClicked()
      try await ctx.waitUntil("the row closes", timeout: 4) { !row.isVisible }
      await d.e2eSelectWorkspace(id: last.id.uuidString)
      try await ctx.waitUntil("on the last workspace", timeout: 3) { app.currentWorkspace === last }
      try await self.sidebarAtRest(ctx, "on last workspace", in: w)
      row.iconClicked()
      try await ctx.waitUntil("the row opens again", timeout: 4) { row.isInteractive }
      try await self.sidebarAtRest(ctx, "grid scrolled row open", in: w)
      frames = app.sidebar.dropFrames
      ctx.expect((frames.visibleWorkspaceFrame(last.id)?.height ?? 0) > WorkspaceRowSlots.cell - 1, "the current workspace's row is in view")
      ctx.expect((frames.visibleWorkspaceFrame(first.id)?.height ?? 0) < WorkspaceRowSlots.cell - 1, "the first row scrolled out of view")
      _ = ctx.capture(w, "workspace-row-grid-scrolled")
      row.iconClicked()
      try await ctx.waitUntil("the row closes again", timeout: 4) { !row.isVisible }
      // The setting set to what it already is resets the drop frames; bottom-bar buttons don't move, so they keep theirs.
      app.workspaceRowSettingChanged()
      try await self.sidebarAtRest(ctx, "row setting reapplied", in: w)
      ctx.expectEqual(Set(app.sidebar.dropFrames.bottomBarWorkspaces.keys),
                      Set(WorkspaceRing.around(app.currentWorkspace, in: app.library).values.map(\.id)),
                      "the bar's workspaces still take dropped pages after the setting is reapplied")
    }

    // The bottom bar: every workspace in its place while they fit, else the current one in the middle and those a swipe or
    // ⌘↑ / ⌘↓ goes to around it.
    s.test("workspace row: the bottom bar keeps every icon in its place while all of them fit, else the current workspace in the middle; a click goes to one, a page dropped on one moves there, a workspace dragged over one isn't reordered; narrow, they leave one at a time; the box opens the picker above itself, whose last line opens the Workspaces sheet",
           requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      let start = app.currentWorkspace, width = app.layout.leftPanelWidth
      ctx.onCleanup {
        app.layout.leftPanelWidth = width
        if row.isVisible { row.dismiss() }
        if let start, app.library.workspaces.contains(start) { app.actions.goToWorkspace(start, userInitiated: false) }
      }
      app.layout.leftPanelWidth = 315
      /// The bar's workspaces left to right, as drawn.
      @MainActor func bar() -> [UUID] {
        E2EViewFrames.ids(prefix: "sidebar.bottomWorkspace.tile.", in: w)
          .compactMap { id in E2EViewFrames.frame(id, in: w).map { (id, $0.minX) } }.sorted { $0.1 < $1.1 }
          .compactMap { UUID(uuidString: $0.0.replacingOccurrences(of: "sidebar.bottomWorkspace.tile.", with: "")) }
      }
      var made: [E2ETree] = []
      for i in 1...6 {
        made.append(try await ctx.workspace(d, "Bar \(i)", tree: i == 3 ? [("dragme", []), ("stay", [])] : [("p\(i)", [])]))
        let list = WorkspaceRing.workspaces(in: app.library, showing: app.currentWorkspace)
        // Three to five, all of them in the bar: a click lights its icon and moves none.
        if (3...5).contains(list.count) {
          let order = list.map(\.id)
          try await ctx.waitUntil("\(list.count) in their order", timeout: 4) { bar() == order }
          try await self.sidebarAtRest(ctx, "\(list.count) workspaces in the bar", in: w)
          let places = order.map { E2EViewFrames.frame("sidebar.bottomWorkspace.\($0.uuidString)", in: w) }
          for (n, target) in list.enumerated() {
            let at = try ctx.unwrap(places[n], target.displayTitle)
            await E2EInput.click(at: NSPoint(x: at.midX, y: at.midY), in: w)
            try await ctx.waitUntil("on \(target.displayTitle)", timeout: 4) { app.currentWorkspace === target }
            try await self.sidebarAtRest(ctx, "on \(target.displayTitle)", in: w)
            ctx.expectEqual(order.map { E2EViewFrames.frame("sidebar.bottomWorkspace.\($0.uuidString)", in: w) }, places, "no icon moved")
            if n == 0 || n == list.count - 1 {
              try await E2EWindowHelpers.captureBothAppearances(ctx, w, "bottom-bar-still-\(list.count)-on-\(n + 1)")
            }
          }
          // Too narrow for five, on the last: the first two come after it, and are back in their places with the room.
          if list.count == 5 {
            app.layout.leftPanelWidth = 290
            try await ctx.waitUntil("the first after the last", timeout: 4) { bar() == [order[3], order[4], order[0], order[1]] }
            try await E2EWindowHelpers.captureBothAppearances(ctx, w, "bottom-bar-still-5-narrower")
            app.layout.leftPanelWidth = 315
            try await ctx.waitUntil("in their order again", timeout: 4) { bar() == order }
          }
        }
        // With one more than it began with (two, on a fresh profile: side by side in the middle), each stands at its place.
        guard i == 1 else { continue }
        let around = WorkspaceRing.bar(app.currentWorkspace, in: app.library).map(\.workspace.id.uuidString)
        for width in [252, LayoutState.minLeftPanelWidth, 315] where around.count <= 2 || width == 315 {
          app.layout.leftPanelWidth = width
          try await ctx.waitUntil("\(around.count) at their places at \(Int(width))", timeout: 4) {
            guard let box = E2EViewFrames.frame("sidebar.allWorkspaces", in: w), let plus = E2EViewFrames.frame("sidebar.create", in: w) else { return false }
            let lefts = WorkspaceBarPlan.lefts(workspaces: around.count, width: plus.maxX - box.minX, corner: box.width)
            return zip(around, lefts).allSatisfy { id, left in
              E2EViewFrames.frame("sidebar.bottomWorkspace.\(id)", in: w).map { abs($0.minX - box.minX - left) <= 1 } == true
            }
          }
          try await E2EWindowHelpers.captureBothAppearances(ctx, w, "bottom-bar-two-\(Int(width))")
        }
      }
      let ws = try made.map { tree in try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == tree.ws }, "a made workspace") }
      @MainActor func frame(_ ws: Workspace) throws -> CGRect {
        try ctx.unwrap(E2EViewFrames.frame("sidebar.bottomWorkspace.\(ws.id.uuidString)", in: w), ws.displayTitle)
      }
      @MainActor func ids(_ range: ClosedRange<Int>) -> [UUID] { range.map { ws[$0].id } }

      try await ctx.step("the third in the middle, then a click on the one after it, then ⌘↑'s step back") {
        app.actions.goToWorkspace(ws[2])
        try await ctx.waitUntil("1 to 5 around the third", timeout: 4) { bar() == ids(0...4) }
        let agents = app.actions.ensureAgents()
        ctx.expect(!bar().contains(agents.id), "Dew's own hidden workspace isn't in the bar")
        try await E2EWindowHelpers.captureBothAppearances(ctx, w, "bottom-bar-five")
        let next = try frame(ws[3])
        ctx.expect(UISuites.contextMenu(at: NSPoint(x: next.midX, y: next.midY), in: w).map { !$0.items.isEmpty } == true,
                   "a right-click on one has the workspace's menu")
        await E2EInput.click(at: NSPoint(x: next.midX, y: next.midY), in: w)
        try await ctx.waitUntil("the fourth in the middle", timeout: 4) { app.currentWorkspace === ws[3] && bar() == ids(1...5) }
        app.actions.goToPreviousWorkspace(opensNewPage: false)
        try await ctx.waitUntil("back", timeout: 4) { app.currentWorkspace === ws[2] && bar() == ids(0...4) }
      }

      try await ctx.step("a page dragged onto the workspace before moves there") {
        let page = made[2]["dragme"]
        try await ctx.waitUntil("the drag source is mounted", timeout: 3) {
          guard let list = app.dragController.tabList, let id = UUID(uuidString: page),
                let i = list.rowIndex(ofTab: id), let (table, r) = list.place(ofRow: i),
                let cell = table.view(atColumn: 0, row: r, makeIfNecessary: true), cell.window === w else { return false }
          cell.layoutSubtreeIfNeeded()
          cell.displayIfNeeded()
          return !cell.bounds.isEmpty
        }
        let from = try ctx.unwrap(await ctx.rowFrame(d, page), "dragme row")
        let onto = try frame(ws[1])
        let startPt = NSPoint(x: from.minX + 60, y: from.midY)
        let g = await E2EDragGesture.begin(at: startPt, in: w)
        await g.move(to: NSPoint(x: startPt.x + 4, y: startPt.y - 14), duration: 0.12)
        try await ctx.waitUntil("page drag started", timeout: 3) { app.sidebar.tabDrag != nil }
        await g.move(to: NSPoint(x: onto.midX, y: onto.midY), duration: 0.35)
        try await ctx.waitUntil("it's the target", timeout: 3) { app.sidebar.tabDrag?.hoveredTarget == .workspace(ws[1].id) }
        await g.release()
        try await ctx.waitUntil("the page moved", timeout: 3) {
          app.sidebar.tabDrag == nil && ctx.order(d, made[1].ws).contains(page) && !ctx.order(d, made[2].ws).contains(page)
        }
        ctx.expect(app.currentWorkspace === ws[2], "the workspace in front stays")
      }

      try await ctx.step("narrower, the outermost leave one at a time and the current one never") {
        var counts: [Int] = []
        for width in stride(from: 315, through: LayoutState.minLeftPanelWidth, by: -5) {
          app.layout.leftPanelWidth = width
          let target = CGFloat(width)
          _ = await ctx.poll(timeout: 0.5) {
            E2EViewFrames.frame("sidebar", in: w).map { abs($0.width - target) <= 1 } ?? false
          }
          let shown = bar()
          if counts.last != shown.count { counts.append(shown.count) }
          ctx.expect(shown.contains(ws[2].id), "the current one at \(width)")
        }
        ctx.expect(counts.first == 5 && zip(counts, counts.dropFirst()).allSatisfy { $0 - $1 == 1 }, "one at a time", "\(counts)")
        try await E2EWindowHelpers.captureBothAppearances(ctx, w, "bottom-bar-narrow")
        // In between, fewer show and the icons stay well apart.
        app.layout.leftPanelWidth = 252
        try await ctx.waitUntil("one each way", timeout: 4) { bar() == ids(1...3) }
        let ends = try ["sidebar.allWorkspaces", "sidebar.create"].map { try ctx.unwrap(E2EViewFrames.frame($0, in: w), $0).midX }
        let middles = [ends[0]] + (try ws[1...3].map { try frame($0).midX }) + [ends[1]]
        ctx.expect(zip(middles, middles.dropFirst()).allSatisfy { $1 - $0 >= WorkspaceBarPlan.roomyStep - 1 }, "well apart", "\(middles)")
        try await E2EWindowHelpers.captureBothAppearances(ctx, w, "bottom-bar-three")
        app.layout.leftPanelWidth = 315
        try await ctx.waitUntil("all five again", timeout: 4) { bar() == ids(0...4) }
      }

      try await ctx.step("the box opens the picker above itself; a workspace dragged from it over the bar isn't reordered; its last line opens the Workspaces sheet") {
        let corner = try ctx.unwrap(E2EViewFrames.frame("sidebar.allWorkspaces", in: w), "the box")
        await E2EInput.click(at: NSPoint(x: corner.midX, y: corner.midY), in: w)
        try await ctx.waitUntil("the picker opens", timeout: 4) { row.isInteractive }
        try await self.sidebarAtRest(ctx, "picker settled", in: w)
        let picker = try ctx.unwrap(row.view.map { $0.convert($0.bounds, to: nil) }, "the picker")
        ctx.expect(picker.minY >= corner.maxY, "above the box", "\(picker) \(corner)")
        try await E2EWindowHelpers.captureBothAppearances(ctx, w, "bottom-bar-picker")
        // The workspace's name only names it: a click there is a click elsewhere, and closes the picker. The row's own event
        // handling (`WorkspaceRowController`) takes that click only while its window is key, so Dew has to be in front.
        try ctx.require(ctx.canUseRealInput(w), "Dew in front: the picker closes on a click outside only then")
        try await E2EWindowHelpers.click(ctx, "workspaceRow.titleText", in: w)
        try await ctx.waitUntil("a click on the workspace's name closes it", timeout: 3) { !row.isVisible }
        await E2EInput.click(at: NSPoint(x: corner.midX, y: corner.midY), in: w)
        try await ctx.waitUntil("the picker opens again", timeout: 4) { row.isInteractive }
        try await self.sidebarAtRest(ctx, "picker reopened", in: w)
        let order = WorkspaceRowSlots.regular(app).map(\.id)
        let visible = WorkspaceRowSlots.regular(app).compactMap { ws in rowTile(d, ws.id.uuidString).map { $0.height >= WorkspaceRowSlots.cell - 1 ? $0 : nil } ?? nil }
        try ctx.require(visible.count >= 2, "two whole lines in view", "\(visible.count)")
        let onto = try frame(ws[1])
        let g = await E2EDragGesture.begin(at: NSPoint(x: visible[0].midX, y: visible[0].midY), in: w)
        await g.move(to: NSPoint(x: visible[0].midX + 16, y: visible[0].midY), duration: 0.12)
        await g.move(to: NSPoint(x: visible[1].minX + visible[1].width * 0.8, y: visible[1].minY + visible[1].height * 0.2), duration: 0.35)
        try await ctx.waitUntil("the drag shows another order", timeout: 3) {
          app.sidebar.workspaceDrag != nil && WorkspaceRowSlots.regular(app).map(\.id) != order
        }
        await g.move(to: NSPoint(x: onto.midX, y: onto.midY), duration: 0.35)
        await g.hover(0.15)
        await g.release()
        try await ctx.waitUntil("the drag ended", timeout: 3) { app.sidebar.workspaceDrag == nil }
        ctx.expectEqual(WorkspaceRowSlots.regular(app).map(\.id), order, "released over the bar, the order stays")
        if !row.isInteractive {
          row.iconClicked()
          try await ctx.waitUntil("the picker again", timeout: 4) { row.isInteractive }
          try await self.sidebarAtRest(ctx, "picker reopened for gallery", in: w)
        }
        ctx.expect(E2EViewFrames.frame("workspaceRow.pinned.\(Workspace.agentsWorkspaceId.uuidString)", in: w) == nil, "no line for Dew's own hidden workspace")
        try await E2EWindowHelpers.click(ctx, "workspaceRow.gallery", in: w)
        try await ctx.waitUntil("the Workspaces sheet", timeout: 4) { app.commandSystem?.env.modals.modal == .workspaceOverview && !row.isVisible }
        app.commandSystem?.env.modals.dismiss()
      }

      // Each window's bar leaves out what the others show.
      try await ctx.step("another window's workspace isn't in this one's bar") {
        let windows = try ctx.unwrap(app.services.windows, "windows")
        let second = windows.openWindow(showing: ws[3], frame: w.frame.offsetBy(dx: 40, dy: -40))
        let w2 = try ctx.unwrap(second.window, "second window")
        ctx.onCleanup { if !second.isClosed { w2.close() } }
        try await ctx.waitUntil("the fourth left the first window's bar", timeout: 4) {
          app.currentWorkspace === ws[2] && !bar().contains(ws[3].id) && bar().contains(ws[4].id)
        }
        w2.close()
        try await ctx.waitUntil("closed: it's back", timeout: 4) { second.isClosed && bar().contains(ws[3].id) }
      }
    }

    // A workspace's own shortcut (`WorkspaceCommands`), set in its settings (`WorkspaceShortcutButton`).
    s.test("workspace settings: the Shortcut row takes the next key pressed, refuses ⌘Q and says why; the key then goes to the workspace from another one",
           requires: shell.union([.commandDriver, .realEngine])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let env = system.env
      let first = try await ctx.workspace(d, "Has a key", tree: [("a", [])], urls: [try ctx.fixture("/tab", ["n": "61"])])
      let second = try await ctx.workspace(d, "Another one", tree: [("b", [])], urls: [try ctx.fixture("/tab", ["n": "62"])])
      let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == first.ws }, "the workspace")
      let id = WorkspaceCommands.id(ws.id)
      ctx.onCleanup {
        env.keyboard.recording = nil
        ws.liveState.editingAttribute = nil
        env.shortcuts.resetToDefault(id)
      }
      try ctx.require(env.shortcuts.appMapping.entries.allSatisfy { !$0.shortcuts.contains(Shortcut("q")) }, "Q runs nothing before")
      await d.e2eSelectWorkspace(id: first.ws)
      try await ctx.waitUntil("on the workspace", timeout: 3) { app.currentWorkspace === ws }
      try await ctx.env.ensureForeground(w)

      let anchor = "workspaceSettings.shortcut"
      @MainActor func button() -> WorkspaceShortcutButton? {
        windowShowing(anchor).flatMap { E2EViewFrames.tagged(anchor, in: $0.0)?.view.superview as? WorkspaceShortcutButton }
      }
      @MainActor func says() -> String? { button()?.accessibilityValue() as? String }
      ws.liveState.editingAttribute = .settings
      try await ctx.waitUntil("the settings, with the Shortcut row", timeout: 5) { button() != nil }
      if let (panel, _) = windowShowing(anchor) {
        try await self.windowAtRest(ctx, "shortcut settings settled", in: panel)
      }
      ctx.expectEqual(says(), "None", "no shortcut yet")
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "workspace-settings-shortcut-none")
      let (panel, box) = try ctx.unwrap(windowShowing(anchor), "the Shortcut row's button")
      await E2EInput.click(at: NSPoint(x: box.midX, y: box.midY), in: panel)
      try await ctx.waitUntil("a click records", timeout: 3) { env.keyboard.recording?.id == id && says() == "Press keys" }

      // ⌘Q straight to the pipeline: a key it missed would quit Dew.
      let quit = try ctx.unwrap(E2EInput.keyEvent(.keyDown, key: try ctx.unwrap(E2EInput.Key.character("q"), "the Q key"), modifiers: .command, in: w), "⌘Q down")
      ctx.expectEqual(system.pipeline.handleKeyDown(KeyEvent(quit), snapshot: system.resolver.snapshot(for: w)), .consume, "the recording takes ⌘Q")
      let why = try ctx.unwrap(env.shortcuts.refusal(Shortcut("q", .command), for: id), "why ⌘Q is refused")
      try await ctx.waitUntil("the row says why", timeout: 3) { says() == why }
      ctx.expect(env.keyboard.recording?.id == id && env.shortcuts.shortcuts(for: id).isEmpty, "it goes on recording, with no keys taken")
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "workspace-settings-shortcut-refused")

      await E2EInput.press("q", in: panel.isKeyWindow ? panel : w)
      if (try? await ctx.waitUntil("Q ends the recording", timeout: 1.5) { env.keyboard.recording == nil }) == nil {
        // As `shortcuts: recording keys…` does when a key doesn't reach the pipeline.
        ctx.log("the key didn't reach the pipeline here: recorded as the pipeline does")
        env.followUserCommands()
        env.shortcuts.update(Shortcut("q"), replacing: nil, for: id)
        env.keyboard.recording = nil
      }
      ctx.expectEqual(env.shortcuts.shortcuts(for: id), [Shortcut("q")], "Q is the workspace's")
      try await ctx.waitUntil("the button shows Q", timeout: 3) { says() == "Q" }
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "workspace-settings-shortcut-q", always: true)

      ws.liveState.editingAttribute = nil
      try await ctx.waitUntil("the settings closed", timeout: 3) { windowShowing(anchor) == nil }
      await d.e2eSelectWorkspace(id: second.ws)
      try await ctx.waitUntil("on the other workspace", timeout: 3) { d.e2eCurrentWorkspaceID() == second.ws }
      _ = try await ctx.readyBrowser(d, w, second["b"])
      try await ctx.env.ensureForeground(w)
      w.makeFirstResponder(nil)
      await E2EInput.press("q", in: w)
      try await ctx.waitUntil("Q goes to the workspace", timeout: 4) { app.currentWorkspace === ws }
      ctx.expect(!ws.tabs.contains(where: \.isFreshNewPage) && env.modals.modal == nil, "on its page: no New Page, no Lazy Search")
    }

    // Tooltips of tiles the pointer isn't on (some scrolled out of view) mustn't come up and stay. The row
    // says which tile the pointer is on (`hoveredTile`), from where the pointer and the tiles really are (with Dew in
    // front: an app in the background shows no tooltips).
    s.test("workspace row grid: only the tile under the pointer shows its tooltip; it goes when the tile scrolls away, and none comes back with the row",
           requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      workspaceRowGrid(ctx, row)
      let start = try ctx.unwrap(app.currentWorkspace, "a current workspace")
      // Enough rows that the first scrolls wholly out of view once the last is revealed (five at the row's width), gone
      // again afterwards.
      var made = 0
      while WorkspaceRowSlots.plan(app, width: row.rowFrame.width).allRows < 5, made < 60 {
        let t = try await ctx.workspace(d, "Tip \(made)", tree: [("t\(made)", [])])
        ctx.onCleanup { await d.e2eDeleteWorkspace(id: t.ws) }
        made += 1
      }
      let regular = WorkspaceRowSlots.regular(app)
      let first = try ctx.unwrap(regular.first, "a first workspace")
      let last = try ctx.unwrap(regular.last, "a last workspace")
      await d.e2eSelectWorkspace(id: first.id.uuidString)
      try await ctx.waitUntil("on the first workspace", timeout: 3) { app.currentWorkspace === first }
      ctx.onCleanup {
        if row.isVisible { row.dismiss() }
        app.actions.goToWorkspace(start)
      }
      try await ctx.env.ensureForeground(w)
      let away = try awayFromSidebar(ctx, w)
      await E2EInput.hover(to: away, in: w)
      try await self.sidebarAtRest(ctx, "away before tooltips", in: w)

      /// Every tooltip on screen now, by its title.
      @MainActor func tips() -> [String] {
        NSApp.windows.compactMap { $0 as? ToolTipWindow }.filter { $0.isVisible && $0.alphaValue > 0.5 }.flatMap { $0.rows.map(\.title) }
      }
      /// The tooltip the tile under the pointer shows (none: the pointer is on no tile).
      @MainActor func expected() -> [String] {
        guard let id = row.hoveredTile else { return [] }
        return WorkspaceRowSlots.byID(app)[id].map { [$0.displayTitle] } ?? []
      }

      row.iconClicked()
      try await ctx.waitUntil("the row opens", timeout: 4) { row.isInteractive }
      ctx.expect(tips().isEmpty && row.hoveredTile == nil, "no tile is hovered with the pointer away", "\(tips())")
      // A tile of the first row (not the current one).
      let second = regular[1]
      let tile = try ctx.unwrap(rowTile(d, second.id.uuidString), "the second tile")
      await E2EInput.hover(to: NSPoint(x: tile.midX, y: tile.midY), in: w)
      try await ctx.waitUntil("the hovered tile's tooltip shows", timeout: 3) { tips() == [second.displayTitle] }
      ctx.expectEqual(row.hoveredTile, second.id, "the row knows the tile the pointer is on")

      // The rows scroll under the still pointer (two fingers, or a switch to a workspace further down): the tile leaves
      // the rows in view, and its tooltip goes with it.
      row.view?.reveal(last)
      _ = await ctx.poll(timeout: 0.5) {
        (app.sidebar.dropFrames.visibleWorkspaceFrame(second.id)?.height ?? 0) < 1
          && !tips().contains(second.displayTitle)
      }
      ctx.expect((app.sidebar.dropFrames.visibleWorkspaceFrame(second.id)?.height ?? 0) < 1, "the tile scrolled out of view")
      ctx.expect(!tips().contains(second.displayTitle), "its tooltip went with it", "\(tips())")
      let hasScrolledTip = !expected().isEmpty ? true : await ctx.poll(timeout: 0.2) { !expected().isEmpty }
      if hasScrolledTip {
        try await ctx.waitUntil("scrolled: only the tile under the pointer shows a tooltip", timeout: 0.9) {
          tips() == expected()
        }
        _ = await ctx.poll(timeout: 0.7) { tips() != expected() }  // Another tile's can still come after it.
      } else {
        _ = await ctx.poll(timeout: 0.7) { row.hoveredTile == second.id || !tips().isEmpty }
      }
      ctx.expect(row.hoveredTile != second.id, "a tile out of view is not hovered")
      ctx.expectEqual(tips(), expected(), "only the tile now under the pointer shows a tooltip")

      // Closed and opened again under the still pointer: nothing comes back from before.
      row.iconClicked()
      try await ctx.waitUntil("the row closes", timeout: 4) { !row.isVisible }
      _ = await ctx.poll(timeout: 0.2) { !tips().isEmpty || row.hoveredTile != nil }
      ctx.expect(tips().isEmpty && row.hoveredTile == nil, "no tooltip with the row closed", "\(tips())")
      row.iconClicked()
      try await ctx.waitUntil("the row opens again", timeout: 4) { row.isInteractive }
      ctx.expect(tips().isEmpty, "no tooltip the moment it opens (each waits its 0.3 s)", "\(tips())")
      let hasReopenTip = !expected().isEmpty ? true : await ctx.poll(timeout: 0.2) { !expected().isEmpty }
      if hasReopenTip {
        try await ctx.waitUntil("open again: only the tile under the pointer shows a tooltip", timeout: 0.9) {
          tips() == expected()
        }
        _ = await ctx.poll(timeout: 0.7) { tips() != expected() }  // Another tile's can still come after it.
      } else {
        _ = await ctx.poll(timeout: 0.7) { !tips().isEmpty }
      }
      ctx.expectEqual(tips(), expected(), "open again: only the tile under the pointer shows a tooltip")

      await E2EInput.hover(to: away, in: w)
      try await ctx.waitUntil("no tooltip with the pointer away", timeout: 3) { tips().isEmpty && row.hoveredTile == nil }
      row.iconClicked()
      try await ctx.waitUntil("the row closes again", timeout: 4) { !row.isVisible }
    }

    // Samples over a tile (pointer moves and the row's 30 Hz poll) reuse the window server's "this window is under the
    // pointer" answer for 0.1 s, as the page list's rows do, instead of asking on every one. A window over the tile
    // still ends its hover; gone again, the tile is hovered again. `DEW_ROW_POINTER_QUERY_EACH=1` asks on every
    // sample. Counts are a provisional diagnostic.
    s.test("workspace row: moves over a tile ask the window server once per 0.1 s, not per move; a window over the row still ends the hover",
           requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      let start = try ctx.unwrap(app.currentWorkspace, "a current workspace")
      if WorkspaceRowSlots.regular(app).count < 2 { _ = try await ctx.workspace(d, "Row asks", tree: [("q1", [])]) }
      await d.e2eSelectWorkspace(id: start.id.uuidString)
      try await ctx.waitUntil("on the first workspace", timeout: 3) { app.currentWorkspace === start }
      let other = try ctx.unwrap(WorkspaceRowSlots.regular(app).first { $0 !== start }, "another workspace's tile")
      ctx.onCleanup {
        if row.isVisible { row.dismiss() }
        app.actions.goToWorkspace(start)
      }
      try await ctx.env.ensureForeground(w)
      let away = try awayFromSidebar(ctx, w)
      await E2EInput.hover(to: away, in: w)
      try await self.sidebarAtRest(ctx, "away before tile asks", in: w)
      row.iconClicked()
      try await ctx.waitUntil("the row opens", timeout: 4) { row.isInteractive }
      let tile = try ctx.unwrap(rowTile(d, other.id.uuidString), "the other workspace's tile")
      await E2EInput.hover(to: NSPoint(x: tile.minX + tile.width * 0.3, y: tile.midY), in: w)
      try await ctx.waitUntil("the tile is hovered", timeout: 3) { row.hoveredTile == other.id }

      // 1. Thirty moves across the tile, ~8 ms apart (as a hand moves, at 120 Hz).
      let samples0 = WorkspaceRowController.tileSamples, asks0 = WorkspaceRowController.windowQueries
      let began = CACurrentMediaTime()
      var lost = 0
      for i in 0..<30 {
        await E2EInput.hover(to: NSPoint(x: tile.minX + tile.width * (0.3 + 0.013 * Double(i)), y: tile.midY), in: w)
        await ctx.sleep(0.008)
        if row.hoveredTile != other.id { lost += 1 }
      }
      let seconds = CACurrentMediaTime() - began
      let samples = WorkspaceRowController.tileSamples - samples0, asks = WorkspaceRowController.windowQueries - asks0
      ctx.metric("workspace_row.tile_30_moves.samples", Double(samples), unit: "count")
      ctx.metric("workspace_row.tile_30_moves.window_queries", Double(asks), unit: "count")
      ctx.log("workspace row tile: \(samples) samples, \(asks) window-server asks in \(String(format: "%.2f", seconds)) s"
              + (WorkspaceRowController.queriesEachSample ? " (DEW_ROW_POINTER_QUERY_EACH: one per sample)" : ""))
      ctx.expectEqual(lost, 0, "the tile stays hovered while the pointer moves across it")
      ctx.expect(samples >= 20, "the moves reached the row", "\(samples) samples")
      if WorkspaceRowController.queriesEachSample {
        ctx.expect(asks >= samples, "with the switch on, one ask per sample", "\(asks) asks, \(samples) samples")
      } else {
        // One per 0.1 s (and the first sample); twice that is slack for a poll tick and a move landing together.
        let allowed = 2 * (Int(seconds / 0.1) + 1)
        ctx.expect(asks <= allowed, "at most one ask per 0.1 s, not one per move", "\(asks) asks, \(samples) samples, allowed \(allowed)")
      }

      // 1b. The pointer held still: the row's poll asks again once the answer is 0.1 s old (it doesn't keep it for good).
      let asksStill = WorkspaceRowController.windowQueries
      _ = await ctx.poll(timeout: 0.3) { WorkspaceRowController.windowQueries > asksStill }
      ctx.expect(WorkspaceRowController.windowQueries > asksStill, "a still pointer still gets asked again after 0.1 s",
                 "\(WorkspaceRowController.windowQueries - asksStill) asks in 0.3 s")

      // 2. A window over the row (over the tile and a little round it): the tile's hover ends by the next ask. This one is
      // Dew's own, so its occlusion change forgets the answer at once; another app's window waits out the 0.1 s instead.
      let cover = NSWindow(contentRect: w.convertToScreen(tile.insetBy(dx: -4, dy: -4)), styleMask: .borderless, backing: .buffered, defer: false)
      cover.isReleasedWhenClosed = false
      cover.backgroundColor = .gray
      cover.level = .floating
      cover.orderFront(nil)
      ctx.onCleanup { cover.orderOut(nil) }
      for i in 0..<4 {
        await E2EInput.hover(to: NSPoint(x: tile.minX + tile.width * (0.5 + 0.02 * Double(i)), y: tile.midY), in: w)
        await ctx.sleep(0.008)
      }
      try await ctx.waitUntil("a window over the row ends the tile's hover", timeout: 0.5) { row.hoveredTile == nil }

      // 3. Gone again: the tile is hovered again.
      cover.orderOut(nil)
      await E2EInput.hover(to: NSPoint(x: tile.minX + tile.width * 0.4, y: tile.midY), in: w)
      try await ctx.waitUntil("the tile hovered again once the window is gone", timeout: 2) { row.hoveredTile == other.id }

      await E2EInput.hover(to: away, in: w)
      row.iconClicked()
      try await ctx.waitUntil("the row closes", timeout: 4) { !row.isVisible }
    }
  }
}

/// The cover follows each landing while the panes stay on the original workspace. Compare the wallpaper
/// along the card's edges, away from the chat and its controls, with the real pages after release.
@MainActor private func checkSwipeBackdrops(_ ctx: E2EContext, app: AppState, window: NSWindow, card: PageCard,
                                            empty: Workspace, destination: Workspace, web: BrowserTab) async throws {
  let mainCard = card
  let scheme = app.colorScheme
  let scene = NewPageLook.pinnedScene
  let frame = window.frame
  defer {
    app.releasePresentation(fade: false)
    app.actions.goToWorkspace(empty)
    NewPageLook.pinnedScene = scene
    app.colorScheme = scheme
    window.setFrame(frame, display: true)
  }
  if E2EShots.enabled, let retina = NSScreen.screens.first(where: { $0.backingScaleFactor == 2 }) {
    window.setFrameOrigin(retina.visibleFrame.origin)
    try await ctx.waitUntil("on the Retina screen", timeout: 3) { window.backingScaleFactor == 2 }
  }
  let chat = try ctx.unwrap(app.actions.createTab(in: destination, url: DewPage.agentThreadURL(UUID())), "a chat's page")
  app.actions.setPrimary(chat, in: destination)
  NewPageLook.pinnedScene = "D1-clouds"
  typealias Pixel = WindowServerCapture.Pixel
  @MainActor func sample(_ name: String) async throws -> (page: [Pixel], toolbar: [Pixel]) {
    try await UISuites().windowAtRest(ctx, "\(name) settled", in: window)
    let image = try ctx.unwrap(E2EShots.enabled ? ctx.capture(window, name) : E2ECapture.windowImage(window), "window image")
    ctx.log("\(name) at \(CGFloat(image.width) / window.frame.width)×")
    var pixels: [Pixel] = []
    for x in [CGFloat(36), card.bounds.width - 36] {
      for y in 2...8 {
        let point = NSPoint(x: x, y: card.bounds.height * CGFloat(y) / 10)
        pixels.append(try ctx.unwrap(E2ECapture.pixel(in: card, at: point, image: image), "backdrop"))
      }
    }
    var toolbar: [Pixel] = []
    if let band = card.subviews.compactMap({ $0 as? ToolbarBandFillView }).first, band.frame.height > 0 {
      // Under the toolbar, in the open stretches between its buttons and the title.
      for fraction: CGFloat in [0.20, 0.26, 0.32, 0.68, 0.72] {
        let point = NSPoint(x: fraction * card.bounds.width, y: band.frame.midY)
        toolbar.append(try ctx.unwrap(E2ECapture.pixel(in: card, at: point, image: image), "toolbar background"))
      }
    }
    return (pixels, toolbar)
  }
  func same(_ a: Pixel, _ b: Pixel) -> Bool {
    abs(a.r - b.r) <= 6 && abs(a.g - b.g) <= 6 && abs(a.b - b.b) <= 6
  }
  // Under a chat's cover the card holds what it shows at alpha 0. Once the cover is anything else, or gone, none of it
  // stays so: only a chat's own New Page, under its glass, is hidden at alpha 0 by design.
  @MainActor func invisible(in card: PageCard? = nil) -> String {
    let card = card ?? mainCard
    guard let top = card.subviews.firstIndex(where: { $0 is PresentationCoverView }) else { return "" }
    let chat = (card === mainCard ? app.displayedPrimaryTab : app.displayedSecondaryTab)?.dewPage == .agentThread
    return card.subviews[..<top].filter { $0.alphaValue == 0 && !($0 is TypingHaloView) && !(chat && $0 is NewPage) }
      .map { "\(type(of: $0))" }.joined(separator: ", ")
  }
  @MainActor func land(_ workspace: Workspace) {
    app.swipeLanding()
    app.actions.goToWorkspace(workspace)
    app.swipeLanded()
  }
  // Watch an actual control over a page header opposite to the wallpaper. The page stays
  // displayed, with its original tint ready for a reversal, while the cover changes.
  @MainActor func sideButton() throws -> TopBarButton {
    try ctx.unwrap(E2EViewFrames.tagged("topbar.splitScreen", in: window)?.view.superview as? TopBarButton, "side page button")
  }
  let source = try ctx.unwrap(web.workspace, "web workspace")
  let original = web.liveState.toolbarAppearance
  defer { web.liveState.toolbarAppearance = original }
  let looks: [ColorSchemeSetting] = E2EShots.enabled ? [.light, .dark, .magic] : [.dark]
  for look in looks {
    app.actions.goToWorkspace(source)
    try await ctx.waitUntil("web page displayed", timeout: 3) { app.displayedPrimaryTab === web }
    try await ctx.waitUntil("web page top edge sampled", timeout: 5) {
      app.runtime.browser(for: web)?.state.topEdgeSampled == true
    }
    app.colorScheme = .system
    app.colorScheme = look
    try await UISuites().windowAtRest(ctx, "source look settled", in: window)
    let wallpaper = PaneToolbarTint(tab: nil, palette: app.palette)
    let header = try ctx.unwrap(RGBA(hex: wallpaper.colorScheme == .light ? "101010" : "FAFAFA"), "header")
    web.liveState.toolbarAppearance = .solid(header)
    let pageInk = PaneToolbarTint(tab: web, palette: app.palette).ink
    _ = try await sample("header-\(look)")
    let button = try sideButton()
    try ctx.require(button.ink == pageInk && pageInk?.isDark != wallpaper.ink?.isDark, "opposite page and wallpaper ink")
    let heldBackground = app.palette.background
    app.holdPresentation()
    land(empty)
    _ = try await sample("header-to-empty-\(look)")
    ctx.expect(button.ink == wallpaper.ink, "controls match the plain wallpaper over a web page (\(look))")
    land(destination)
    _ = try await sample("header-to-chat-\(look)")
    ctx.expect(button.ink?.isDark == ColorMath.isDark(window.effectiveAppearance),
               "controls follow the frost's veil over a web page (\(look))")
    ctx.expect(app.displayedPrimaryTab === web && app.palette.background == heldBackground, "the original page and palette stay held")
    land(source)
    _ = try await sample("header-return-\(look)")
    ctx.expect(button.ink == pageInk, "returning restores the web page's controls")
    land(empty)
    app.releasePresentation(fade: true)
    try await ctx.waitUntil("empty workspace", timeout: 3) { app.displayedPrimaryTab == nil }
    let plain = try await sample("plain-\(look)")
    ctx.expect(button.ink == wallpaper.ink, "the controls keep their ink through release")
    let background = app.palette.background
    app.holdPresentation()
    land(destination)
    try ctx.require(destination.primaryTab?.dewPage == .agentThread, "a chat on the landed workspace")
    let held = try await sample("held-\(look)")
    // A chat lies on the panels' glass: its cover matches the settled chat (below), whatever the picture under it.
    ctx.expect(app.palette.background == background, "the cover leaves the held window's palette alone")
    land(empty)
    let back = try await sample("return-\(look)")
    ctx.expect(invisible().isEmpty, "a plain landing after a chat shows what the card holds again (\(look))", invisible())
    ctx.expect(zip(plain.page, back.page).allSatisfy(same) && zip(plain.toolbar, back.toolbar).allSatisfy(same),
               "returning restores the sharp picture (\(look))")
    land(destination)
    let again = try await sample("again-\(look)")
    ctx.expect(app.presentationHold != nil && app.displayedPrimaryTab == nil, "the intermediate page never shows")
    app.releasePresentation(fade: true)
    try await ctx.waitUntil("chat shown", timeout: 3) { app.displayedPrimaryTab === destination.primaryTab }
    let settled = try await sample("settled-\(look)")
    ctx.expect(invisible().isEmpty, "nothing in the card stays invisible once the chain settles (\(look))", invisible())
    ctx.expect(zip(plain.page, settled.page).contains { !same($0, $1) }, "the settled chat frosts the plain wallpaper")
    for picture in [held, again] {
      let toolbar = zip(picture.toolbar, settled.toolbar).filter(same).count
      ctx.log("\(look) held and settled toolbar: \(toolbar)/5 samples match")
      ctx.expect(toolbar == 5, "the chat's frost continues behind the toolbar (\(look))")
      let matches = zip(picture.page, settled.page).filter(same).count
      ctx.log("\(look) held and settled backdrop: \(matches)/\(settled.page.count) samples match")
      ctx.expect(matches >= settled.page.count - 2, "the cover matches the chat's frost (\(look))")
    }
  }
  // Leaving a frosted page for a private workspace hides the picture. Canceling back reveals the real page at once.
  let incognito = app.actions.createPrivateWorkspace(goTo: false)
  app.holdPresentation()
  land(empty)
  let sharp = try await sample("plain-over-chat")
  land(incognito)
  let covered = try await sample("private-cover")
  ctx.expect(app.presentationHold != nil && covered.page.allSatisfy { same($0, covered.page[0]) }, "no wallpaper on a private cover")
  land(destination)
  app.releasePresentation(fade: false)
  let cancelled = try await sample("canceled")
  ctx.expect(!zip(sharp.toolbar, cancelled.toolbar).allSatisfy(same), "canceling back to the chat restores frost behind the toolbar")
  ctx.expect(card.subviews.compactMap { $0 as? PresentationCoverView }.allSatisfy(\.isHidden),
             "an immediate reveal leaves no cover over the chat")
  ctx.expect(invisible().isEmpty, "nothing in the card stays invisible after an immediate reveal", invisible())

  // A loose side page on the destination leaves Downloads open. Its wallpaper is on the hidden card, and the controls,
  // on the main page's row beside Downloads, keep that page's ink, not the side chat's frost: the main page is the web
  // page, its header inked opposite to the frost.
  let panel = app.rightPanel
  let (view, showing) = (panel.sideViewType, panel.showing)
  defer { panel.sideViewType = view; panel.showing = showing }
  let side = try ctx.unwrap(app.actions.createTab(in: source, url: DewPage.agentThreadURL(UUID()), displayInSideView: true), "side chat")
  app.actions.setSecondary(side, in: source)
  panel.sideViewType = .downloadManager
  panel.showing = true
  try await ctx.waitUntil("Downloads open", timeout: 3) { panel.showing }
  app.actions.goToWorkspace(source)
  try await ctx.waitUntil("the web page beside Downloads", timeout: 3) { app.displayedPrimaryTab === web }
  let frost = PaneToolbarTint(backdrop: app.palette, frosted: true)
  let header = try ctx.unwrap(RGBA(hex: frost.colorScheme == .light ? "101010" : "FAFAFA"), "header")
  web.liveState.toolbarAppearance = .solid(header)
  try ctx.require(PaneToolbarTint(tab: web, palette: app.palette).ink?.isDark != frost.ink?.isDark, "a page ink opposite to the side chat's frost")
  app.holdPresentation()
  land(empty)
  land(source)
  _ = try await sample("downloads-over-side-chat")
  try ctx.require(panel.showing && panel.sideViewType == .downloadManager && app.presentationHold?.sideBackdrop == .frosted,
                  "Downloads stays over the side chat")
  let control = try sideButton()
  let mainInk = PaneToolbarTint(tab: app.displayedPrimaryTab, palette: app.palette).ink
  ctx.expect(control.ink == mainInk, "controls beside Downloads keep the main page's ink")
  // The side chat's card went to alpha 0 under its own cover, behind Downloads: released, it shows what it holds again.
  @MainActor func cards(in view: NSView) -> [PageCard] {
    view.subviews.flatMap { sub in (sub as? PageCard).map { [$0] } ?? cards(in: sub) }
  }
  let sideCards = cards(in: try ctx.unwrap(window.contentView, "content")).filter { $0 !== card }
  try ctx.require(sideCards.contains { !invisible(in: $0).isEmpty }, "the side chat's card under its cover, its views at alpha 0")
  app.releasePresentation(fade: false)
  try await UISuites().windowAtRest(ctx, "released beside Downloads", in: window)
  for side in sideCards {
    ctx.expect(invisible(in: side).isEmpty, "the side chat's card shows what it holds once released", invisible(in: side))
  }
}

/// A tagged view in whichever visible window holds it (popovers are windows of their own), and that window.
@MainActor func windowShowing(_ id: String) -> (NSWindow, NSRect)? {
  for window in NSApp.windows where window.isVisible {
    if let frame = E2EViewFrames.frame(id, in: window) { return (window, frame) }
  }
  return nil
}

/// The grid look, for a test of the grid (the list is the default, `WorkspaceRowLayout`): switched in place, the row's
/// plan asked again, and the switch put back at the end.
@MainActor func workspaceRowGrid(_ ctx: E2EContext, _ row: WorkspaceRowController) {
  let layout = WorkspaceRowLayout.shared
  let wasList = layout.isList
  layout.isList = false
  row.planChanged()
  ctx.onCleanup { layout.isList = wasList; row.planChanged() }
}

/// The setting on, the sidebar docked and shown (restored after).
@MainActor
func workspaceRowOn(_ ctx: E2EContext, _ app: AppState) throws {
  let layout = app.layout
  if layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
  let (floating, shown, wasOn) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel, app.preferences.enableWorkspaceRow)
  app.setLeftPanel(showing: true, floating: false)
  app.preferences.enableWorkspaceRow = true
  app.workspaceRowSettingChanged()
  ctx.onCleanup {
    app.preferences.enableWorkspaceRow = wasOn
    app.workspaceRowSettingChanged()
    app.setLeftPanel(showing: shown, floating: floating)
  }
}

/// The bottom left box hidden, as a person can (put back after): the title opens the row then, under itself.
@MainActor
func workspaceTitleOpensRow(_ ctx: E2EContext, _ app: AppState) async throws {
  let before = app.preferences.buttonLayout
  ctx.onCleanup { app.preferences.buttonLayout = before }
  var layout = before
  layout.remove(.builtIn(.allWorkspaces), from: .sidebarBottom)
  app.preferences.buttonLayout = layout
  try await ctx.waitUntil("with the box hidden, the title opens the workspaces", timeout: 3) { !app.workspaceRow.opensFromCorner }
  if let w = NSApp.windows.first(where: { $0.isVisible && E2EViewFrames.frame("workspaceRow.toggle", in: $0) != nil }) {
    try await UISuites().sidebarAtRest(ctx, "title opens row settled", in: w)
  }
}

/// A workspace's tile in the open row, the part in view (window coordinates).
@MainActor
private func rowTile(_ d: any E2EShellDriving, _ workspaceID: String) -> NSRect? {
  (d as? E2EShellAdapter)?.e2eVisibleWorkspaceTileFrame(workspaceID: workspaceID)
}

/// A point over the page, off the sidebar.
@MainActor
private func awayFromSidebar(_ ctx: E2EContext, _ w: NSWindow) throws -> NSPoint {
  let content = try ctx.unwrap(w.contentView, "content view")
  return NSPoint(x: content.bounds.maxX - 60, y: content.bounds.midY)
}

/// A two-finger gesture at a window point, as a trackpad's: began (unless `began` is false: the caller posted it),
/// `dx` per packet `gap` seconds apart, ended, then a short momentum the swipe eats. Quartz phases: began 1, changed 2,
/// ended 4.
@MainActor
func workspaceSwipeGesture(_ ctx: E2EContext, _ w: NSWindow, at point: NSPoint, dx: [CGFloat], dy: CGFloat = 0,
                           gap: TimeInterval, began: Bool = true) async {
  if began { E2EInput.scroll(dx: 0, dy: 0, at: point, in: w, phase: NSEvent.Phase(rawValue: 1)) }
  for d in dx {
    await ctx.sleep(gap)
    E2EInput.scroll(dx: d, dy: dy, at: point, in: w, phase: NSEvent.Phase(rawValue: 2))
  }
  await ctx.sleep(gap)
  E2EInput.scroll(dx: 0, dy: 0, at: point, in: w, phase: NSEvent.Phase(rawValue: 4))
  for (i, m) in [Int64(1), 2, 2, 3].enumerated() {
    await ctx.sleep(0.016)
    E2EInput.scroll(dx: (dx.last ?? 0) * (i < 3 ? 0.5 : 0), dy: dy, at: point, in: w, momentum: m)
  }
}

extension UISuites {
  /// The pixel rows of `area` (top-left window points) that hold ink (pixels unlike `background`), each as its middle's
  /// distance from the window's top in points; nil when the area draws none.
  @MainActor
  static func inkRows(_ image: CGImage, area: CGRect, scale: CGFloat, background: E2ECapture.Pixel) -> [CGFloat]? {
    let px = CGRect(x: area.minX * scale, y: area.minY * scale, width: area.width * scale, height: area.height * scale).integral
    guard let crop = image.cropping(to: px), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    let width = crop.width, height = crop.height
    var buf = [UInt8](repeating: 0, count: width * height * 4)
    guard let cg = CGContext(data: &buf, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    cg.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
    var rows: [CGFloat] = []
    for y in 0..<height {
      let inked = (0..<width).contains { x in
        let i = (y * width + x) * 4
        return max(abs(Int(buf[i]) - background.r), abs(Int(buf[i + 1]) - background.g), abs(Int(buf[i + 2]) - background.b)) > 40
      }
      if inked { rows.append((px.minY + CGFloat(y) + 0.5) / scale) }
    }
    return rows.isEmpty ? nil : rows
  }

  /// The middle (points from the window's top) of the ink in `rows`.
  static func middle(of rows: [CGFloat]) -> CGFloat {
    guard let first = rows.min(), let last = rows.max() else { return 0 }
    return (first + last) / 2
  }
}
