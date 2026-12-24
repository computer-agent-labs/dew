#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

private final class Sizes { var samples = 0; var off = 0; var seen = Set<String>() }

/// Whether a menu began tracking (set from its notification, on the main thread).
/// A context menu's run: that it began and ended, and the item it ran, if any (by its title).
private final class MenuTracking: @unchecked Sendable { var began = false; var ended = false; var chosen: String? }

/// What the pin's run-loop observer read: when, and the controls drawn then (`drawn(in:)`).
private final class PinSamples { var list: [(time: TimeInterval, controls: [(id: String, frame: NSRect)])] = [] }
/// What a divider drag saw: the accent pill, the pointer and the panel's edge at one step, and the steps the panel wasn't out.
@MainActor private final class Seen { var pill: NSRect?; var pointer = NSPoint.zero; var edge: CGFloat?; var hidden: [Int] = [] }
private final class Moves { var worst: CGFloat = 0; var samples = 0; var parts: [String: CGPoint] = [:]; var drift: CGFloat = 0; var driftPart = "" }

/// The floating sidebar comes out as a panel over the page instead of moving it (`SidebarContainer`,
/// `ShellGeometry.sidebarPanel`). Revealed from hidden,
/// collapsed or in focus mode, by the left edge or the override key: the page stays where it is on every frame, the
/// panel shows over it 4 pt in from the window's edges, a click on the panel stays in it, and the page beside it still
/// takes clicks. The page is the red fixture (a red band at its top), read under the panel and beside it.
///
/// Everything in the sidebar moves with it (the favorites mustn't land in place before the panel slides in, as when the
/// sidebar was rebuilt on each peek and the favorites' lazy grid skipped its insertion transition): with two
/// favorites, the favorites and the workspace title keep their place in the panel on every frame of the reveal. Hidden,
/// the panel is past the window's left edge (it stays mounted). Hiding a docked sidebar slides the column out as it is,
/// never turning into the panel's size on the way.
extension UISuites {
  func addFloatingSidebarPanelTests(_ s: E2ESuite) {
    // In front: the override key reveals the sidebar only while Dew is the active app.
    s.test("floating sidebar: revealed, collapsed or in focus mode, it's a panel over the page, which doesn't move",
           requires: [.shellDriver, .fixtures, .realEngine, .captures, .foreground]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let layout = app.layout
      let ids = try await ctx.workspace(d, "Peek", tree: [("t", [])], urls: [try ctx.fixture("/theme/red.html")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
      let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "browser")
      // Tiles in the favorites' grid (removed afterwards; never ones that were there before).
      let favoritesBefore = Set(app.library.allFavorites.map(\.id))
      ctx.onCleanup { UISuites.removeFavorites(app, except: favoritesBefore) }
      for path in ["/theme/green.html", "/theme/blue.html"] where app.actions.favoritePlacesLeft >= 1 {
        _ = app.actions.addFavorite(url: try ctx.fixture(path), open: false)
      }
      try await ctx.waitUntil("an applet tile shows", timeout: 3) { E2EViewFrames.frame("applets.tile.0", in: w) != nil }
      let (floating, shown) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel)
      defer {
        env.setOverrideMode(false)
        if app.focus.focusMode { app.setFocusMode(false) }
        app.setLeftPanel(showing: shown, floating: floating)
      }
      let height = try ctx.unwrap(w.contentView, "content view").bounds.height
      /// With the edge: a real hover reveal (and hide) needs the window key.
      let edgeWorks = w.isKeyWindow

      @MainActor func card() -> NSRect? { browser.view.superview.map { $0.convert($0.bounds, to: nil) } }
      @MainActor func page() -> NSRect { browser.view.convert(browser.view.bounds, to: nil) }
      /// The sidebar's frame: the panel's while it floats, past the window's left edge while hidden.
      @MainActor func sidebar() -> NSRect? { E2EViewFrames.frame("sidebar", in: w, pastLeftEdge: true) }
      /// Samples `body` on every run-loop turn while `action` runs and `settle` passes (removed even if `action` throws).
      @MainActor func sampling(_ body: @escaping @MainActor () -> Void, settle: TimeInterval, _ action: () async throws -> Void) async throws {
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, _ in
          MainActor.assumeIsolated { body() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        defer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        try await action()
        await ctx.sleep(settle)  // the frames sampled through the motion's end
      }
      /// The panel, when any of it is in the window.
      @MainActor func panel() -> NSRect? { sidebar().flatMap { $0.maxX > 0 ? $0 : nil } }
      /// The red band at the page's top (window coordinates), at `x`.
      @MainActor func band(_ image: CGImage, x: CGFloat, _ label: String) throws -> E2ECapture.Pixel {
        let top = page().maxY
        let rect = NSRect(x: x - 30, y: top - 140, width: 60, height: 100)
        return try ctx.unwrap(E2ERegion(image, rect, windowHeight: height, scale: CGFloat(image.width) / w.frame.width), "\(label) region").dominant
      }
      let red = E2ECapture.Pixel(r: 255, g: 0, b: 0)

      for focusMode in [false, true] {
        let mode = focusMode ? "focus mode" : "collapsed"
        if focusMode {
          app.setFocusMode(true)
          _ = await ctx.poll(timeout: 1.2) { !layout.showLeftPanel && layout.leftPanelFloatingEnabled && panel() == nil }
          try await self.windowAtRest(ctx, "\(mode): hidden, settled", in: w)
        } else if let docked = sidebar(), !layout.leftPanelFloatingEnabled, layout.showLeftPanel {
          // Hiding the docked column: it slides out at its own size; it never takes the panel's on the way.
          let sizes = Sizes()
          try await sampling({
            guard let f = sidebar() else { return }
            sizes.samples += 1
            if abs(f.width - docked.width) > 0.5 || abs(f.height - docked.height) > 0.5 { sizes.off += 1; sizes.seen.insert(NSStringFromSize(f.size)) }
          }, settle: 1.2) { app.setLeftPanel(showing: false, floating: true) }
          ctx.log("\(mode): hiding the docked column (\(NSStringFromSize(docked.size))): \(sizes.samples) samples, \(sizes.off) at another size \(sizes.seen.sorted())")
          ctx.expect(sizes.samples > 10 && sizes.off == 0, "\(mode): a docked sidebar slides out as the column, not the panel",
                     "\(sizes.off) of \(sizes.samples) frames at \(sizes.seen.sorted())")
        } else {
          ctx.log("\(mode): the sidebar wasn't docked and shown at the start: the docked hide isn't checked")
          app.setLeftPanel(showing: false, floating: true)
          _ = await ctx.poll(timeout: 1.2) { !layout.showLeftPanel && layout.leftPanelFloatingEnabled && panel() == nil }
          try await self.windowAtRest(ctx, "\(mode): hidden, settled", in: w)
        }
        ctx.expect(!layout.showLeftPanel && layout.leftPanelFloatingEnabled, "\(mode): the sidebar is hidden")
        ctx.expect(panel() == nil && sidebar() != nil, "\(mode): hidden, the panel is past the window's left edge (still mounted)",
                   sidebar().map(NSStringFromRect) ?? "not mounted")
        let cardBefore = try ctx.unwrap(card(), "\(mode): page card"), pageBefore = page()
        let width = layout.savedLeftPanelWidth, inset = ShellGeometry.floatingSidebarInset
        let under = inset + width / 2, beside = inset + width + 80
        let before = try ctx.unwrap(ctx.capture(w, "floating-panel-\(focusMode ? "focus" : "collapsed")-hidden"), "\(mode): capture")
        ctx.expect(try band(before, x: under, "hidden").close(to: red, tolerance: 40), "\(mode): hidden, the page's red band shows at the left")

        // Reveal, sampling on every run-loop turn: the page's card (a shove would move it on some frame), and where the
        // favorites and the workspace title are in the sidebar once it has the panel's size (a sidebar hidden from docked
        // swaps to it at the start, off screen); anything that doesn't move with it shows up as a change.
        let moves = Moves()
        let cardView = try ctx.unwrap(browser.view.superview, "page container")
        let panelHeight = height - 2 * inset
        var byEdge = false
        try await sampling({
          let now = cardView.convert(cardView.bounds, to: nil)
          moves.worst = max(moves.worst, abs(now.minX - cardBefore.minX), abs(now.width - cardBefore.width),
                            abs(now.minY - cardBefore.minY), abs(now.height - cardBefore.height))
          moves.samples += 1
          guard let whole = sidebar(), abs(whole.height - panelHeight) <= 0.5 else { return }
          for part in ["applets.tile.0", "sidebar.workspaceTitle"] {
            guard let f = E2EViewFrames.frame(part, in: w, pastLeftEdge: true) else { continue }
            let offset = CGPoint(x: f.minX - whole.minX, y: f.minY - whole.minY)
            if let first = moves.parts[part] {
              let d = max(abs(offset.x - first.x), abs(offset.y - first.y))
              if d > moves.drift { moves.drift = d; moves.driftPart = part }
            } else {
              moves.parts[part] = offset
            }
          }
        }, settle: 0.6) {
          if focusMode {
            // Holding the override key (fn): the same call the key pipeline makes on flagsChanged.
            env.setOverrideMode(true)
            try await ctx.waitUntil("\(mode): the override key reveals the sidebar", timeout: 2) { layout.showLeftPanel }
          } else if edgeWorks {
            for _ in 0..<3 where !layout.showLeftPanel {
              await E2EInput.hover(to: NSPoint(x: 0.5, y: height / 2), in: w)
              _ = await ctx.poll(timeout: 0.12) { layout.showLeftPanel }
            }
            try await ctx.waitUntil("\(mode): the left edge reveals the sidebar", timeout: 2) { layout.showLeftPanel }
            byEdge = true
          } else {
            ctx.log("\(mode): revealed as the edge hover does (background run: the window isn't key)")
            withAppAnimation(.fastSnap) { layout.showLeftPanel = true }
            app.updateMouseShield()
          }
          try await ctx.waitUntil("\(mode): the panel shows", timeout: 2) { panel() != nil }
        }
        ctx.log(String(format: "\(mode): %d samples, the page's card moved by %.1f pt at most", moves.samples, moves.worst))
        ctx.expect(moves.samples > 10, "\(mode): sampled through the animation", "\(moves.samples)")
        ctx.expect(moves.worst <= 0.5, "\(mode): the page's card doesn't move or shrink on any frame", String(format: "%.1f pt", moves.worst))
        ctx.log(String(format: "\(mode): sidebar parts sampled: %@; largest drift %.1f pt (%@)", moves.parts.keys.sorted().joined(separator: ", "),
                       moves.drift, moves.driftPart))
        ctx.expect(moves.parts.count == 2, "\(mode): an applet tile and the workspace title were sampled", moves.parts.keys.sorted().joined(separator: ", "))
        ctx.expect(moves.drift <= 0.5, "\(mode): the applet tiles and the workspace title move with the sidebar on every frame",
                   String(format: "%@ drifted %.1f pt", moves.driftPart, moves.drift))
        ctx.expectEqual(page(), pageBefore, "\(mode): the page isn't resized")

        let p = try ctx.unwrap(panel(), "\(mode): panel")
        ctx.log("\(mode): panel \(NSStringFromRect(p)), card \(NSStringFromRect(cardBefore)), window height \(height)")
        ctx.expect(abs(p.minX - inset) <= 0.5 && abs(p.minY - inset) <= 0.5 && abs(height - p.maxY - inset) <= 0.5,
                   "\(mode): the panel is \(inset) pt in from the window's left, top and bottom edges", NSStringFromRect(p))
        ctx.expect(abs(p.width - width) <= 0.5, "\(mode): the panel is the sidebar's width", "\(p.width) vs \(width)")
        ctx.expect(p.minX < cardBefore.minX && p.maxX > cardBefore.minX, "\(mode): the panel lies over the page card's left edge")

        let after = try ctx.unwrap(ctx.capture(w, "floating-panel-\(focusMode ? "focus" : "collapsed")-shown"), "\(mode): capture")
        let underColor = try band(after, x: under, "under the panel"), besideColor = try band(after, x: beside, "beside the panel")
        ctx.log("\(mode): under the panel \(underColor), beside it \(besideColor)")
        ctx.expect(!underColor.close(to: red, tolerance: 60), "\(mode): the panel covers the page's band", "\(underColor)")
        if focusMode {
          // Holding the override key also dims the page.
          ctx.expect(besideColor.r > 100 && besideColor.r > 3 * max(besideColor.g, besideColor.b),
                     "\(mode): beside the panel the page shows, dimmed while the key is held", "\(besideColor)")
        } else {
          ctx.expect(besideColor.close(to: red, tolerance: 40), "\(mode): beside the panel the page shows as before", "\(besideColor)")
        }

        // A click on the panel stays in the sidebar; beside it, the page takes it.
        let content = try ctx.unwrap(w.contentView, "content view")
        @MainActor func hit(_ point: NSPoint) -> NSView? { content.hitTest(content.superview?.convert(point, from: nil) ?? point) }
        let onPanel = hit(NSPoint(x: p.minX + 30, y: p.minY + p.height * 0.35))
        ctx.expect(onPanel.map { !$0.isDescendant(of: cardView) } ?? false, "\(mode): a click on the panel doesn't reach the page",
                   onPanel.map { String(describing: type(of: $0)) } ?? "nil")
        if focusMode {
          ctx.log("\(mode): while the override key is held its dim takes the clicks beside the panel")
        } else {
          let onPage = hit(NSPoint(x: beside, y: p.midY))
          ctx.expect(onPage.map { $0.isDescendant(of: cardView) } ?? false, "\(mode): beside the panel the page takes the click",
                     onPage.map { String(describing: type(of: $0)) } ?? "nil")
        }

        // Hide: let go of the key, or leave the panel. Just past the sidebar's width is still on it (it starts 4 pt in).
        if focusMode {
          env.setOverrideMode(false)
        } else if byEdge {
          await E2EInput.hover(to: NSPoint(x: width + inset / 2, y: height / 2), in: w)
          _ = await ctx.poll(timeout: 0.4) { !layout.showLeftPanel }
          ctx.expect(layout.showLeftPanel, "\(mode): the pointer on the panel's right end keeps it open")
          await E2EInput.hover(to: NSPoint(x: beside + 200, y: height / 2), in: w)
        } else {
          withAppAnimation(.fastSnap) { layout.showLeftPanel = false }
          app.updateMouseShield()
        }
        try await ctx.waitUntil("\(mode): hidden again", timeout: 2) { !layout.showLeftPanel }
        try await ctx.waitUntil("\(mode): the panel is past the window's edge", timeout: 2) { panel() == nil }
        ctx.expectEqual(card(), cardBefore, "\(mode): the page's card is where it was")
        if focusMode { app.setFocusMode(false) }
        try await self.windowAtRest(ctx, "\(mode): done, settled", in: w)
      }
    }

    // The hidden sidebar stays mounted past the window's edge, so a popover anchored in it (Workspace
    // Settings, asked for by a workspace created from the command bar) would open out there. It waits for the sidebar.
    s.test("floating sidebar: Workspace Settings asked for while it's hidden opens once it shows, beside it",
           requires: [.shellDriver]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let layout = app.layout
      _ = try await ctx.workspace(d, "Peek settings", tree: [("t", [])])
      let workspace = try ctx.unwrap(app.currentWorkspace, "workspace")
      let (floating, shown) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel)
      defer {
        workspace.liveState.editingAttribute = nil
        app.setLeftPanel(showing: shown, floating: floating)
      }
      @MainActor func popover() -> NSWindow? {
        NSApp.windows.first { $0 !== w && $0.isVisible && String(describing: type(of: $0)).contains("Popover") }
      }
      app.setLeftPanel(showing: false, floating: true)
      try await ctx.waitUntil("the sidebar hidden", timeout: 3) { !layout.showLeftPanel }
      try await self.windowAtRest(ctx, "the sidebar hidden, settled", in: w)
      workspace.liveState.editingAttribute = .settings
      _ = await ctx.poll(timeout: 0.8) { popover() != nil }
      ctx.expect(popover() == nil, "hidden: no popover yet", popover().map { NSStringFromRect($0.frame) } ?? "")
      withAppAnimation(.fastSnap) { layout.showLeftPanel = true }
      try await ctx.waitUntil("shown: Workspace Settings opens", timeout: 3) { popover() != nil }
      try await self.windowAtRest(ctx, "the sidebar out", in: w)
      try await ctx.waitUntilSteady("the popover in place") { popover()?.frame }
      let title = try ctx.unwrap(E2EViewFrames.frame("sidebar.workspaceTitle", in: w), "workspace title")
      let titleOnScreen = w.convertToScreen(title)
      let frame = try ctx.unwrap(popover(), "popover").frame
      ctx.log("title \(NSStringFromRect(titleOnScreen)), popover \(NSStringFromRect(frame))")
      ctx.expect(frame.minX >= titleOnScreen.maxX - 20 && frame.minX <= titleOnScreen.maxX + 40,
                 "the popover opens beside the title on screen", "popover x \(frame.minX), title right edge \(titleOnScreen.maxX)")
      ctx.expect(layout.showingLeftPanelPopover, "it holds the sidebar open")
    }

    // A bug: in a floating sidebar the left edge revealed, a folder's Change Icon picker
    // closed on a click on its tabs, and the sidebar went with it. Two defects found: the picker held nothing, so the
    // edge's hover rules could hide the sidebar while it was open; and a divider's row never noticed its picker was
    // asked for (it never opened). The first close as reported isn't reproduced (a direct real-pointer path passes on
    // main); now the picker holds the sidebar out as the workspace's settings and the "+" menu do, and lets go when it
    // closes. A move off the sidebar just before the picker opens sets off a hide first (the hover's 100 ms), as a
    // pointer crossing to its menu's Change Icon can.
    s.test("floating sidebar: a folder's or divider's icon picker holds it out through a tab switch and the pointer over the page, and lets go when it closes",
           requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      // In the people's sidebar: a swipe preview's copy of the folder's row opened a second picker (`FolderRow.drawOnly`).
      try workspaceRowOn(ctx, app)
      let layout = app.layout
      if layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
      let t = try await ctx.workspace(d, "Floating icon", tree: [("f1", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "the workspace")
      let (floating, shown) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel)
      ctx.onCleanup {
        app.sidebar.iconPickerItemID = nil
        app.setLeftPanel(showing: shown, floating: floating)
      }
      app.commandSystem?.env.run(.newFolder)
      try await ctx.waitUntil("a folder", timeout: 3) { !workspace.folders.isEmpty }
      app.sidebar.renamingFolderItemID = nil
      let folder = try ctx.unwrap(workspace.folders.first, "the folder")
      let divider = app.actions.createDivider(in: folder)
      app.sidebar.renamingFolderItemID = nil
      let content = try ctx.unwrap(w.contentView, "content view")
      let height = content.bounds.height
      let away = NSPoint(x: content.bounds.maxX - 60, y: height / 2)
      // The Icons tab's cells are SF Symbols' names (plain ASCII); the Emojis tab's aren't.
      let prefix = "workspaceSettings.iconCell."
      /// The window and, while it shows, the picker's own window, each captured with its frame on screen (in points),
      /// so the two can be put together as they were on screen.
      @MainActor func shot(_ name: String) {
        ctx.log("shot \(name)-window frame \(NSStringFromRect(w.frame))")
        _ = ctx.capture(w, "\(name)-window")
        if let pw = windowShowing("iconPicker.tab.Icons")?.0 {
          ctx.log("shot \(name)-picker frame \(NSStringFromRect(pw.frame))")
          _ = ctx.capture(pw, "\(name)-picker")
        }
      }
      for (what, id, rowID) in [("folder", folder.id, "folderRow.\(folder.id.uuidString)"),
                                ("divider", divider.id, "dividerRow.\(divider.id.uuidString)")] {
        app.setLeftPanel(showing: false, floating: true)
        try await ctx.env.ensureForeground(w)
        try await ctx.waitUntil("\(what): the sidebar hidden", timeout: 3) { !layout.showLeftPanel }
        try await self.windowAtRest(ctx, "\(what): the sidebar hidden, settled", in: w)
        for _ in 0..<3 where !layout.showLeftPanel {
          await E2EInput.hover(to: NSPoint(x: 0.5, y: height / 2), in: w)
          _ = await ctx.poll(timeout: 0.12) { layout.showLeftPanel }
        }
        try await ctx.waitUntil("\(what): the left edge reveals the sidebar", timeout: 2) { layout.showLeftPanel }
        try await self.windowAtRest(ctx, "\(what): the floating sidebar out", in: w)
        let row = try ctx.unwrap(E2EViewFrames.frame(rowID, in: w), "the \(what)'s row")
        await E2EInput.hover(to: NSPoint(x: row.midX, y: row.midY), in: w)
        // A move off the panel to the key window, then at once what its menu's Change Icon asks (`Menus`): the hover's
        // hide is set off before the picker opens.
        if let move = E2EInput.mouseEvent(.mouseMoved, at: away, in: w) { E2EInput.dispatch(move, via: .send) }
        ctx.expect(w.isKeyWindow, "\(what): the browser window is key as the hide is set off")
        app.sidebar.iconPickerItemID = id
        try await ctx.waitUntil("\(what): the picker opens", timeout: 3) { windowShowing("iconPicker.tab.Icons") != nil }
        ctx.expect(layout.showingLeftPanelPopover, "\(what): the picker holds the sidebar")
        // Past the hover's 100 ms, before any other move: the hide set off before the picker opened didn't run.
        _ = await ctx.poll(timeout: 0.25) { !(layout.showLeftPanel && layout.sidebarVisible) }
        ctx.expect(layout.showLeftPanel && layout.sidebarVisible, "\(what): the hide set off before it opened didn't run")
        shot("icon-picker-\(what)-opened")
        let (pw, iconsTab) = try ctx.unwrap(windowShowing("iconPicker.tab.Icons"), "the \(what)'s picker")
        // Into the picker. With the main window key, AppKit hands it the moves over a panel that takes none (in its own
        // coordinates, past the sidebar): both are sent, as the window server would.
        let onTab = pw.convertPoint(toScreen: NSPoint(x: iconsTab.midX, y: iconsTab.midY))
        await E2EInput.hover(to: w.convertPoint(fromScreen: onTab), in: w)
        await E2EInput.hover(to: NSPoint(x: iconsTab.midX, y: iconsTab.midY), in: pw)
        await ctx.sleep(0.3)  // the pointer rests on the tab before the click, as a hand's does
        await E2EInput.click(at: NSPoint(x: iconsTab.midX, y: iconsTab.midY), in: pw)
        let symbols = {
          let values = E2EViewFrames.ids(prefix: prefix, in: pw).map { $0.dropFirst(prefix.count) }
          return !values.isEmpty && values.allSatisfy { $0.allSatisfy(\.isASCII) }
        }
        try await ctx.waitUntil("\(what): the click switches to the Icons tab", timeout: 2) { symbols() }
        _ = await ctx.poll(timeout: 0.6) { windowShowing("iconPicker.tab.Icons")?.0 !== pw || !layout.sidebarVisible }
        ctx.expect(windowShowing("iconPicker.tab.Icons")?.0 === pw, "\(what): the picker is still open after the tab switch")
        ctx.expect(layout.sidebarVisible, "\(what): the sidebar is still out after the tab switch")
        // Over the page, far from the sidebar: still held.
        await E2EInput.hover(to: away, in: w)
        _ = await ctx.poll(timeout: 0.8) {
          !(layout.showLeftPanel && layout.sidebarVisible) || windowShowing("iconPicker.tab.Icons") == nil
        }
        ctx.expect(layout.showLeftPanel && layout.sidebarVisible, "\(what): the sidebar stays out while the picker is open")
        ctx.expect(windowShowing("iconPicker.tab.Icons") != nil, "\(what): the picker stays open")
        shot("icon-picker-\(what)-icons-tab-pointer-on-page")
        // Esc closes it; the hold goes, and with the pointer away the sidebar hides.
        await E2EInput.press(.escape, in: pw)
        try await ctx.waitUntil("\(what): Esc closes the picker and lets go of the sidebar", timeout: 3) {
          windowShowing("iconPicker.tab.Icons") == nil && !layout.showingLeftPanelPopover && app.sidebar.iconPickerItemID == nil
        }
        await E2EInput.hover(to: NSPoint(x: away.x - 4, y: away.y + 4), in: w)
        try await ctx.waitUntil("\(what): with the pointer away, the sidebar hides", timeout: 3) {
          !layout.showLeftPanel && !layout.sidebarVisible
        }
      }
    }

    // The same report, through the window server as a person does it: the real pointer to the left edge, a right-click
    // on the folder, Change Icon typed into its menu, the pointer into the picker and a click on Icons. Events posted
    // to a window skip what the window server decides (which window is key, where moves go, the menu's tracking), and
    // the reported picker closed before its sidebar hid. Needs the Mac's PostEvent grant (physical Macs); without it
    // the events never arrive and it says so.
    s.test("floating sidebar: a folder's icon picker opened from its menu survives real clicks on its tabs and the pointer over the page",
           requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let layout = app.layout
      if layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
      // Page previews on, and two pages each shown once (a title each), r1 shown: r2's row gets a hover card.
      let previews = app.preferences.pagePreviews
      app.preferences.pagePreviews = true
      ctx.onCleanup { app.preferences.pagePreviews = previews }
      let t = try await ctx.workspace(d, "Floating icon real", tree: [("r1", []), ("r2", [])])
      for name in ["r2", "r1"] {
        try await ctx.clickRow(d, w, t[name])
        _ = try await ctx.readyBrowser(d, w, t[name], fixtureReady: false)
        try await self.windowAtRest(ctx, "\(name) shown", in: w)
      }
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "the workspace")
      let (floating, shown) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel)
      ctx.onCleanup {
        app.sidebar.iconPickerItemID = nil
        app.setLeftPanel(showing: shown, floating: floating)
      }
      app.commandSystem?.env.run(.newFolder)
      try await ctx.waitUntil("a folder", timeout: 3) { !workspace.folders.isEmpty }
      app.sidebar.renamingFolderItemID = nil
      let folder = try ctx.unwrap(workspace.folders.first, "the folder")
      app.setLeftPanel(showing: false, floating: true)
      try await ctx.env.ensureForeground(w)
      try await ctx.waitUntil("the sidebar hidden", timeout: 3) { !layout.showLeftPanel }
      try await self.windowAtRest(ctx, "the sidebar hidden, settled", in: w)
      let screenHeight = try ctx.unwrap(NSScreen.screens.first, "the main display").frame.maxY
      /// A real pointer event at `point` in `window` (through the window server).
      @MainActor func post(_ type: CGEventType, _ point: NSPoint, in window: NSWindow, button: CGMouseButton = .left) {
        let screen = window.convertPoint(toScreen: point)
        E2ERealInput.post(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: screen.x, y: screenHeight - screen.y),
                mouseButton: button))
      }
      /// The real pointer along a line, as a hand moves it (60 moves a second).
      @MainActor func glide(from a: NSPoint, to b: NSPoint, in window: NSWindow, steps: Int = 18) async {
        for i in 1...steps {
          let k = CGFloat(i) / CGFloat(steps)
          post(.mouseMoved, NSPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k), in: window)
          await ctx.sleep(1.0 / 60)  // a hand's pace: 60 moves a second
        }
      }
      @MainActor func key(_ code: CGKeyCode) async {
        for down in [true, false] {
          E2ERealInput.post(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down))
          await ctx.sleep(0.03)  // a key's press and release, as typed
        }
      }
      let content = try ctx.unwrap(w.contentView, "content view")
      let height = content.bounds.height
      let middle = NSPoint(x: content.bounds.midX, y: height / 2)
      guard CGPreflightPostEventAccess() else { throw E2EEnvBlocked(description: "no event-posting access: real clicks needed") }
      await glide(from: middle, to: NSPoint(x: 0.5, y: height / 2), in: w)
      try await ctx.waitUntil("the real pointer at the left edge reveals the sidebar", timeout: 2) { layout.showLeftPanel }
      try await self.windowAtRest(ctx, "the floating sidebar out", in: w)
      let row = try ctx.unwrap(E2EViewFrames.frame("folderRow.\(folder.id.uuidString)", in: w), "the folder's row")
      let onRow = NSPoint(x: row.midX, y: row.midY)
      await glide(from: NSPoint(x: 0.5, y: height / 2), to: onRow, in: w)
      await ctx.sleep(0.3)  // the pointer rests on the row before the right-click, as a hand's does
      let tracking = MenuTracking()
      let observers = [
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { _ in
          tracking.began = true
        },
        NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { _ in
          tracking.ended = true
        },
        NotificationCenter.default.addObserver(forName: NSMenu.didSendActionNotification, object: nil, queue: nil) { note in
          tracking.chosen = (note.userInfo?["MenuItem"] as? NSMenuItem)?.title
        },
      ]
      ctx.onCleanup { observers.forEach { NotificationCenter.default.removeObserver($0) } }
      post(.rightMouseDown, onRow, in: w, button: .right)
      await ctx.sleep(0.05)  // a click's press and release
      post(.rightMouseUp, onRow, in: w, button: .right)
      try await ctx.waitUntil("the folder's menu opens", timeout: 3) { tracking.began }
      await ctx.sleep(0.3)  // macOS's menu tracking takes keys once it has drawn (nothing in the app says when)
      // "Ch" picks Change Icon by type-select (Copy All Links is the other C), Return runs it.
      await key(8)
      await key(4)
      await ctx.sleep(0.2)  // type-select picks the row before Return
      await key(36)
      do {
        try await ctx.waitUntil("Change Icon opens the picker", timeout: 3) { windowShowing("iconPicker.tab.Icons") != nil }
      } catch {
        // What the menu and the app did with "Ch" and Return, for a failure that doesn't come back on its own.
        let front = NSWorkspace.shared.frontmostApplication
        ctx.log("""
          no picker: the menu \(tracking.ended ? "closed" : "still open"), running \(tracking.chosen.map { "\"\($0)\"" } ?? "nothing"); \
          Dew active \(NSApp.isActive), front app \(front?.bundleIdentifier ?? "none"), key window \
          \(NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "none"), the picker's item \
          \(app.sidebar.iconPickerItemID.map { $0 == folder.id ? "the folder" : "another" } ?? "none")
          """)
        throw error
      }
      try await self.windowAtRest(ctx, "the picker settled", in: try ctx.unwrap(windowShowing("iconPicker.tab.Icons"), "the picker").0)
      let (pw, iconsTab) = try ctx.unwrap(windowShowing("iconPicker.tab.Icons"), "the picker")
      let tabInW = w.convertPoint(fromScreen: pw.convertPoint(toScreen: NSPoint(x: iconsTab.midX, y: iconsTab.midY)))
      // As reported: down the sidebar over a page's row first, resting there (its hover card comes), then over to
      // the picker's tabs.
      let pageRow = await ctx.rowFrame(d, t["r2"])
      let page = try ctx.unwrap(pageRow, "page r2's row")
      let onPage = NSPoint(x: page.midX, y: page.midY)
      await glide(from: onRow, to: onPage, in: w)
      try await ctx.waitUntil("resting on page r2's row brings its hover card", timeout: 3) {
        NSApp.windows.contains { $0.isVisible && $0 is PageHoverCardWindow }
      }
      await ctx.sleep(0.3)  // resting on the row with its hover card up
      await glide(from: onPage, to: tabInW, in: w, steps: 30)
      await ctx.sleep(0.4)  // the pointer rests on the tab before the click, as a hand's does
      ctx.log("before the click: picker key \(pw.isKeyWindow), main key \(w.isKeyWindow), sidebar shown \(layout.showLeftPanel) visible \(layout.sidebarVisible)")
      post(.leftMouseDown, tabInW, in: w)
      await ctx.sleep(0.06)  // a click's press and release
      post(.leftMouseUp, tabInW, in: w)
      let prefix = "workspaceSettings.iconCell."
      let symbols = {
        let values = E2EViewFrames.ids(prefix: prefix, in: pw).map { $0.dropFirst(prefix.count) }
        return !values.isEmpty && values.allSatisfy { $0.allSatisfy(\.isASCII) }
      }
      _ = await ctx.poll(timeout: 1) { symbols() }
      _ = await ctx.poll(timeout: 0.6) {
        windowShowing("iconPicker.tab.Icons")?.0 !== pw || !symbols() || !layout.sidebarVisible
      }
      ctx.log("after the click: picker shown \(windowShowing("iconPicker.tab.Icons") != nil), Icons tab \(symbols()), sidebar shown \(layout.showLeftPanel) visible \(layout.sidebarVisible)")
      ctx.expect(windowShowing("iconPicker.tab.Icons")?.0 === pw, "the picker is still open after a real click on its Icons tab")
      ctx.expect(symbols(), "the click switched to the Icons tab")
      ctx.expect(layout.sidebarVisible, "the sidebar is still out after the click")
      await glide(from: tabInW, to: NSPoint(x: content.bounds.maxX - 60, y: height / 2), in: w)
      _ = await ctx.poll(timeout: 0.8) { windowShowing("iconPicker.tab.Icons") == nil || !layout.sidebarVisible }
      ctx.expect(windowShowing("iconPicker.tab.Icons") != nil && layout.sidebarVisible, "with the pointer over the page, both stay")
      await key(53)
      try await ctx.waitUntil("Esc closes the picker", timeout: 3) { windowShowing("iconPicker.tab.Icons") == nil }
    }
  }
}

/// One frame of the window stream as sRGB pixels, a part of it in window points (from the window's top-left), read by
/// `DockFrame.pixel`. Only `region` is decoded.
private struct DockFrame {
  let scale: CGFloat
  let region: NSRect
  private let width: Int
  private let height: Int
  private let buffer: [UInt8]

  init?(_ image: CGImage, windowWidth: CGFloat, region: NSRect) {
    let scale = CGFloat(image.width) / windowWidth
    let crop = CGRect(x: region.minX * scale, y: region.minY * scale, width: region.width * scale, height: region.height * scale).integral
    guard let part = image.cropping(to: crop), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    var buffer = [UInt8](repeating: 0, count: part.width * part.height * 4)
    let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
      guard let c = CGContext(data: raw.baseAddress, width: part.width, height: part.height, bitsPerComponent: 8,
                              bytesPerRow: part.width * 4, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
      c.draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
      return true
    }
    guard drawn else { return nil }
    self.scale = scale
    self.region = NSRect(x: crop.minX / scale, y: crop.minY / scale, width: CGFloat(part.width) / scale, height: CGFloat(part.height) / scale)
    width = part.width
    height = part.height
    self.buffer = buffer
  }

  /// The pixel rows and columns of a rect in window points (from the top-left), clipped to the region.
  func pixels(_ rect: NSRect) -> (xs: Range<Int>, ys: Range<Int>) {
    let x0 = max(0, Int(((rect.minX - region.minX) * scale).rounded(.down))), x1 = min(width, Int(((rect.maxX - region.minX) * scale).rounded(.up)))
    let y0 = max(0, Int(((rect.minY - region.minY) * scale).rounded(.down))), y1 = min(height, Int(((rect.maxY - region.minY) * scale).rounded(.up)))
    return (x0..<max(x0, x1), y0..<max(y0, y1))
  }

  func rgb(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
    let i = (y * width + x) * 4
    return (Int(buffer[i]), Int(buffer[i + 1]), Int(buffer[i + 2]))
  }

  /// The close and minimize lights' colors (strongly red or orange, saturated), not glass tinted by the page.
  func isLight(_ x: Int, _ y: Int) -> Bool {
    let (r, g, b) = rgb(x, y)
    let high = max(r, g, b), low = min(r, g, b)
    return r == high && high > 170 && Double(high - low) / Double(high) > 0.55 && g < 210
  }

  /// The red fixture's own red (the page's band), not a tint through glass.
  func isPageRed(_ x: Int, _ y: Int) -> Bool {
    let (r, g, b) = rgb(x, y)
    return r > 200 && g < 70 && b < 70
  }

  /// Bands of pixel rows with any light in `rect` (the stoplights' rows): their centers, in points from the top.
  func lightRows(in rect: NSRect) -> [CGFloat] {
    let (xs, ys) = pixels(rect)
    var bands: [Range<Int>] = []
    var start: Int?
    for y in ys {
      let lit = xs.contains { isLight($0, y) }
      if lit, start == nil { start = y }
      if !lit, let s = start { bands.append(s..<y); start = nil }
    }
    if let s = start { bands.append(s..<ys.upperBound) }
    // Two pixels or more apart are separate rows (antialiased edges stay in one).
    var merged: [Range<Int>] = []
    for band in bands {
      if let last = merged.last, band.lowerBound - last.upperBound <= 2 { merged[merged.count - 1] = last.lowerBound..<band.upperBound } else { merged.append(band) }
    }
    return merged.filter { $0.count >= Int(3 * scale) }.map { region.minY + CGFloat($0.lowerBound + $0.upperBound) / 2 / scale }
  }

  /// Pixels of the page's red in `rect`.
  func pageRed(in rect: NSRect) -> Int {
    let (xs, ys) = pixels(rect)
    var n = 0
    for y in ys where y % 2 == 0 { for x in xs where x % 2 == 0 && isPageRed(x, y) { n += 1 } }
    return n
  }

  /// Mean brightness of each pixel row (`rows: true`) or column of `rect`, as differences between neighbors (what the
  /// rows' words make, whatever the ground under them).
  func profile(_ rect: NSRect, rows: Bool) -> [Double] {
    let (xs, ys) = pixels(rect)
    let outer = rows ? ys : xs, inner = rows ? xs : ys
    var means: [Double] = []
    for o in outer {
      var sum = 0
      for i in inner {
        let (r, g, b) = rows ? rgb(i, o) : rgb(o, i)
        sum += r + g + b
      }
      means.append(Double(sum) / Double(max(1, inner.count * 3)))
    }
    return zip(means.dropFirst(), means).map { $0.0 - $0.1 }
  }

  /// How far (points) what `frame` shows is from where `settled` shows it: the shift of `frame`'s profile that matches
  /// `settled`'s best, within `reach` points either way.
  static func shift(_ frame: [Double], _ settled: [Double], reach: CGFloat, scale: CGFloat) -> CGFloat {
    let limit = Int(reach * scale)
    var best = (shift: 0, cost: Double.infinity)
    for s in -limit...limit {
      var cost = 0.0, n = 0
      for i in frame.indices where i + s >= 0 && i + s < settled.count {
        cost += abs(frame[i] - settled[i + s])
        n += 1
      }
      guard n > frame.count / 2 else { continue }
      if cost / Double(n) < best.cost { best = (s, cost / Double(n)) }
    }
    return CGFloat(best.shift) / scale
  }
}

/// A shell motion (`LayerMotion`'s, keyed "dew.") still runs on `view`'s layer or one under it.
@MainActor private func shellMotionRuns(in view: NSView) -> Bool {
  func runs(_ layer: CALayer) -> Bool {
    if layer.animationKeys()?.contains(where: { $0.hasPrefix("dew.") }) == true { return true }
    return layer.sublayers?.contains(where: runs) ?? false
  }
  return view.layer.map(runs) ?? false
}

/// With the sidebar hidden, the pointer at the window's left edge shows it as a panel over the page; locking it there
/// (the shortcut, or the panel's sidebar button) keeps the sidebar still and moves only the page underneath. The bug
/// this guards: the sidebar jumped up the header's height and slid back, two sets of stoplights drew at once at
/// different heights, and the panel's glass went at once, showing the page under the rows.
///
/// On the left and, mirrored, on the right (Sidebar position Right, the right edge's panel), and on the left under developer
/// Slow motion, whose slowed window clock the landing must follow. Read from the window stream
/// (what the window server shows): on every frame from the dock on, one row of stoplights at the top bar's height; the
/// sidebar's header row at its height; the sidebar's rows within 1 pt of where they end up and within 4.5 pt sideways (the docked
/// column is 4 pt nearer the edge than the panel's); and none of the page's red under the sidebar's column. Then the top
/// bar's own sidebar button is the one there. The page's own slide as it docks is `ui/sidebar: opening and closing it*`'s
/// "docking" (UISidebarPageClipTests).
extension UISuites {
  func addFloatingSidebarDockTests(_ s: E2ESuite) {
    // In front: a window on a desktop that isn't shown gets few frames drawn, and the stoplights are gray in a window that
    // isn't key.
    s.test("floating sidebar: docking the hover-shown panel (left or right, the shortcut or its button), only the page moves", timeout: 240,
           requires: [.shellDriver, .fixtures, .realEngine, .captures, .foreground]) { ctx in
      guard E2EWindowStream.isAvailable else { try ctx.skip("no Screen Recording permission (the window stream needs it)") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      if app.layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
      let layout = app.layout
      let red = try ctx.fixture("/theme/red.html")
      let ids = try await ctx.workspace(d, "Dock", tree: [("t", []), ("a", []), ("b", []), ("c", []), ("e", [])],
                                        urls: [red, try ctx.fixture("/tab", ["n": "alpha"]), try ctx.fixture("/tab", ["n": "beta"]),
                                               try ctx.fixture("/tab", ["n": "gamma"]), try ctx.fixture("/tab", ["n": "delta"])])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
      let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "browser")
      let (floating, shown, placement) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel, app.sidebarPlacement)
      defer {
        app.sidebarPlacement = placement
        app.setLeftPanel(showing: shown, floating: floating)
      }
      let toggle = try ctx.unwrap(app.commandSystem?.env.shortcuts.shortcuts(for: .toggleLeftPanel).first, "the sidebar's shortcut")
      let height = w.contentView?.bounds.height ?? w.frame.height
      let windowWidth = w.contentView?.bounds.width ?? w.frame.width
      let width = layout.savedLeftPanelWidth
      let inset = ShellGeometry.floatingSidebarInset

      @MainActor func view(_ matches: (NSView) -> Bool) -> NSView? {
        var found: NSView?
        func walk(_ v: NSView) {
          if matches(v) { found = v; return }
          for sub in v.subviews where found == nil { walk(sub) }
        }
        w.contentView.map(walk)
        return found
      }
      let sidebar = try ctx.unwrap(view { $0 is Sidebar } as? Sidebar, "the sidebar's view")
      let topBar = try ctx.unwrap(view { $0 is TopBar }, "the top bar's view")
      /// The sidebar and the top bar have no shell motion left (a slide or a dock over, and a dock in place landed).
      @MainActor func still() -> Bool { !sidebar.isDockingInPlace && !shellMotionRuns(in: sidebar) && !shellMotionRuns(in: topBar) }

      // Each edge by each way, and once more with developer Slow motion (4× slower: the window's layers' clock, which the
      // landing has to follow; a wall-clock wait landed a slowed glide early, the glass gone while the page was under it).
      let cases = [SidebarPlacement.left, .right].flatMap { side in ["shortcut", "button"].map { (side, $0, false) } }
        + [(SidebarPlacement.left, "shortcut", true)]
      for (side, way, slow) in cases {
        let file = "\(side.rawValue)-\(way)\(slow ? "-slow-motion" : "")"
        let way = "\(side.rawValue), \(way)\(slow ? ", Slow motion 4× slower" : "")"
        if slow {
          let prefs = app.preferences
          let (wasShown, wasOn) = (prefs.developerModeShown, prefs.developerMode)
          ctx.onCleanup {
            app.setDeveloperSpeed(.normal)
            app.setBoolPreference(.developerMode, wasOn)
            prefs.developerModeShown = wasShown
          }
          prefs.developerModeShown = true
          app.setBoolPreference(.developerMode, true)
          app.setDeveloperSpeed(.fourTimesSlower, wholeClock: true)
        }
        let onRight = side == .right
        if app.sidebarPlacement != side { app.sidebarPlacement = side }
        /// Window points from the left edge, measured in from the sidebar's own edge.
        func x(_ inFromEdge: CGFloat) -> CGFloat { onRight ? windowWidth - inFromEdge : inFromEdge }
        /// A rect `inFromEdge` to `inFromEdge + width` in from the sidebar's edge.
        func strip(_ inFromEdge: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> NSRect {
          NSRect(x: onRight ? windowWidth - inFromEdge - width : inFromEdge, y: y, width: width, height: height)
        }
        app.setLeftPanel(showing: false, floating: true)
        try await ctx.waitUntil("\(way): hidden, its slide over", timeout: slow ? 8 : 3) { !layout.showLeftPanel && still() }
        // Shown as its edge shows it (after a 50 ms rest there).
        for _ in 0..<3 where !layout.showLeftPanel {
          await E2EInput.hover(to: NSPoint(x: x(0.5), y: height / 2), in: w)
          _ = await ctx.poll(timeout: 0.6) { layout.showLeftPanel }
        }
        if !layout.showLeftPanel {
          ctx.log("\(way): the edge didn't reveal it (the window isn't key?): shown as the edge does")
          withAppAnimation(.fastSnap) { layout.showLeftPanel = true }
          app.updateMouseShield()
        }
        try await ctx.waitUntil("\(way): the panel shows", timeout: 2) { layout.showLeftPanel && layout.leftPanelFloatingEnabled }
        // The pointer on the panel keeps it open.
        await E2EInput.hover(to: NSPoint(x: x(inset + width / 2), y: height / 2), in: w)
        // In, not only shown: a slide that hasn't started yet is still, too.
        try await ctx.waitUntil("\(way): the panel is in, its slide over", timeout: slow ? 8 : 3) {
          layout.showLeftPanel && still() && view { $0.accessibilityIdentifier() == "topbar.sidebarToggle"
            && sequence(first: $0, next: \.superview).contains { $0 is PanelHeader } }
            .map { w.contentView?.bounds.contains($0.convert($0.bounds, to: nil)) == true } == true
        }
        let pageTop = height - browser.view.convert(browser.view.bounds, to: nil).maxY
        // The panel's own sidebar button (the top bar's, under the panel, has the same id).
        let button = way.hasSuffix("button") ? try ctx.unwrap(view { $0.accessibilityIdentifier() == "topbar.sidebarToggle"
          && sequence(first: $0, next: \.superview).contains { $0 is PanelHeader } }.map { $0.convert($0.bounds, to: nil) },
          "the panel's sidebar button") : nil

        let stream = try await E2EWindowStream.start(w, maxFrames: slow ? 500 : 150)
        ctx.onCleanup { _ = await stream.stop() }
        try await ctx.waitUntil("\(way): the window stream's first frame", timeout: 3) { stream.frameCount > 0 }
        let t0 = ProcessInfo.processInfo.systemUptime
        if let button {
          await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: w)
        } else {
          await LagInput.press(toggle, in: w)
        }
        try await ctx.waitUntil("\(way): docked", timeout: 2) { !layout.leftPanelFloatingEnabled && layout.showLeftPanel }
        // Laid out for the dock (at the window's edge: gliding there, or landed), then until its motions are over.
        try await ctx.waitUntil("\(way): the dock's motion is over", timeout: slow ? 8 : 3) {
          (onRight ? abs(sidebar.frame.maxX - windowWidth) : abs(sidebar.frame.minX)) <= 0.5 && still()
        }
        let frames = await stream.stop().filter { $0.contentScale == 1 }
        let docked = try ctx.unwrap(E2EViewFrames.frame("sidebar", in: w), "the docked sidebar")
        ctx.expect(abs(onRight ? docked.maxX - windowWidth : docked.minX) <= 0.5 && abs(docked.width - width) <= 0.5,
                   "\(way): docked at the window's edge, the sidebar's width",
                   NSStringFromRect(docked))

        // Window points from the top-left: the stoplights' corner (on the left whichever side the sidebar is), the
        // sidebar's header row and its column's rows (clear of the workspace tiles and the panel's edges), the page's
        // red band where the column is.
        let region = NSRect(x: 0, y: 0, width: windowWidth, height: height)
        let lightsArea = NSRect(x: 6, y: 0, width: 70, height: 60)
        let header = strip(10, 0, width - 20, 60)
        let rows = strip(64, 110, width - 90, min(300, height - 200))
        let redStrip = strip(14, pageTop + 60, width - 24, 60)
        let after = frames.filter { $0.time >= t0 }
        // Settled: the window as it is now, landed (a landing changes nothing on screen, so the stream may send no frame
        // of it). Every frame is measured against it, the last ones before the landing included.
        let landed = try ctx.unwrap(ctx.capture(w, "dock-\(way)-landed"), "\(way): a capture once landed")
        let settled = try ctx.unwrap(DockFrame(landed, windowWidth: w.frame.width, region: region), "\(way): a settled frame")
        let settledRows = settled.profile(rows, rows: true), settledColumns = settled.profile(rows, rows: false)
        let settledHeader = settled.profile(header, rows: true)
        let lightRow = try ctx.unwrap(settled.lightRows(in: lightsArea).first, "\(way): the stoplights, settled")
        var lines: [String] = [], doubled: [String] = [], missing = 0, worstDY: CGFloat = 0, worstDX: CGFloat = 0, redFrames = 0
        var worstHeaderDY: CGFloat = 0
        for (i, frame) in after.enumerated() {
          guard let pixels = DockFrame(frame.image, windowWidth: w.frame.width, region: region) else { continue }
          let lights = pixels.lightRows(in: lightsArea)
          let dy = DockFrame.shift(pixels.profile(rows, rows: true), settledRows, reach: 60, scale: pixels.scale)
          let dx = DockFrame.shift(pixels.profile(rows, rows: false), settledColumns, reach: 12, scale: pixels.scale)
          let headerDY = DockFrame.shift(pixels.profile(header, rows: true), settledHeader, reach: 28, scale: pixels.scale)
          worstHeaderDY = max(worstHeaderDY, abs(headerDY))
          let pageRed = pixels.pageRed(in: redStrip)
          if lights.isEmpty { missing += 1 }
          if lights.count > 1 || lights.contains(where: { abs($0 - lightRow) > 1 }) { doubled.append(String(format: "%d", i)) }
          worstDY = max(worstDY, abs(dy))
          worstDX = max(worstDX, abs(dx))
          if pageRed > 0 { redFrames += 1 }
          lines.append(String(format: "%6.1fms lights at %@, header %.1f pt down, rows %.1f pt down %.1f pt across, page red under the column %d px",
                              (frame.time - t0) * 1000, lights.map { String(format: "%.1f", $0) }.joined(separator: ","), headerDY, dy, dx,
                              pageRed))
          // The sidebar's side of the frames, for a look (every one with DEW_E2E_RECORD_VIDEO=1, for a review video).
          let shot = strip(0, 0, width + 160, height)
          if E2EVideoRecorder.isRequested || i % 6 == 0,
             let part = frame.image.cropping(to: CGRect(x: shot.minX * pixels.scale, y: 0, width: shot.width * pixels.scale,
                                                        height: shot.height * pixels.scale).integral),
             let png = E2ECapture.pngData(part) {
            ctx.attach(png, name: String(format: "dock-%@-%03d-%.0fms.png", file, i, (frame.time - t0) * 1000))
          }
        }
        ctx.attach(Data(lines.joined(separator: "\n").utf8), name: "dock-\(file)-frames.txt", allowedWhenPrivate: true)
        ctx.log(String(format: "%@: %d frames, stoplights at %.1f; doubled or off on %d, missing on %d; header off by up to %.1f pt down; rows off by up to %.1f pt down, %.1f across; the page's red under the column on %d",
                       way, after.count, lightRow, doubled.count, missing, worstHeaderDY, worstDY, worstDX, redFrames))
        ctx.expect(after.count >= 10, "\(way): frames recorded through the dock", "\(after.count)")
        ctx.expect(doubled.isEmpty, "\(way): one row of stoplights, at the top bar's height, on every frame", "frames \(doubled.joined(separator: ","))")
        ctx.expect(missing == 0, "\(way): the stoplights show on every frame", "missing on \(missing)")
        ctx.expect(worstHeaderDY <= 1, "\(way): the sidebar's header row stays at its height on every frame",
                   String(format: "%.1f pt", worstHeaderDY))
        ctx.expect(worstDY <= 1, "\(way): the sidebar's rows stay at their height on every frame", String(format: "%.1f pt", worstDY))
        ctx.expect(worstDX <= 4.5, "\(way): the sidebar's rows move at most the 4 pt to the docked column", String(format: "%.1f pt", worstDX))
        ctx.expect(redFrames == 0, "\(way): the page never shows through the sidebar", "\(redFrames) frames")
        // The top bar's own button, over the docked column, is the one there now (the panel's header is out).
        let settledButton = try ctx.unwrap(E2EViewFrames.frame("topbar.sidebarToggle", in: w), "the sidebar button")
        ctx.expect(onRight ? settledButton.minX > windowWidth - width : settledButton.maxX < width,
                   "\(way): the sidebar button is over the docked column", NSStringFromRect(settledButton))
      }
    }

    // With the address in the sidebar, collapsing it enters Focus, and the edge shows it as a panel whose header also
    // holds the page's buttons (Side Page), Ask Dew staying beside navigation. Pinning it from there (its button, or the
    // shortcut's command) leaves Focus and docks it in place: the sidebar was already in sight, so every control in its
    // top rows stays where it is, once each, for the whole glide; only the pin button's icon turns to collapse. Read on
    // every run-loop turn from before the press until the dock has landed: the top bar buttons drawn there (no hidden view
    // above them, their layers' presented opacity over 0.05), against where they are once landed. The bug this guards:
    // the panel's header gave up the page's buttons the moment the dock began, so until it landed a second Ask Dew stood
    // beside the stoplights in the pin button's place and Side Page slid along the row, then everything snapped back.
    s.test("floating sidebar: pinning the hover-shown sidebar with the address in it keeps its top rows' controls in place (left or right, its button or the shortcut)",
           timeout: 240, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      if app.layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let layout = app.layout
      let ids = try await ctx.workspace(d, "Pin", tree: [("t", []), ("a", [])],
                                        urls: [try ctx.fixture("/tab", ["n": "alpha"]), try ctx.fixture("/tab", ["n": "beta"])])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
      let (floating, shown, placement) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel, app.sidebarPlacement)
      let savedAddress = app.preferences.addressBarInSidebar
      defer {
        if app.focus.focusMode { app.setFocusMode(false) }
        app.setBoolPreference(.addressBarInSidebar, savedAddress)
        app.sidebarPlacement = placement
        app.setLeftPanel(showing: shown, floating: floating)
      }
      let height = w.contentView?.bounds.height ?? w.frame.height
      let windowWidth = w.contentView?.bounds.width ?? w.frame.width
      let width = layout.savedLeftPanelWidth
      let inset = ShellGeometry.floatingSidebarInset

      @MainActor func view(_ matches: (NSView) -> Bool) -> NSView? {
        var found: NSView?
        func walk(_ v: NSView) {
          if matches(v) { found = v; return }
          for sub in v.subviews where found == nil { walk(sub) }
        }
        w.contentView.map(walk)
        return found
      }
      let sidebar = try ctx.unwrap(view { $0 is Sidebar } as? Sidebar, "the sidebar's view")
      let topBar = try ctx.unwrap(view { $0 is TopBar }, "the top bar's view")
      @MainActor func still() -> Bool { !sidebar.isDockingInPlace && !shellMotionRuns(in: sidebar) && !shellMotionRuns(in: topBar) }
      /// The top bar buttons the layout shows in `area` (window points, from the bottom-left): their ids and frames, left to
      /// right, as the views have them (no hidden view above them, their layers' opacity over 0.05). Read from the views,
      /// not the layers' presentation: the two can disagree for a turn (the landing's, the panel's header out at 50 pt down
      /// read at its old opacity), and nothing then is drawn where either says.
      @MainActor func drawn(in area: NSRect) -> [(id: String, frame: NSRect)] {
        var found: [(id: String, frame: NSRect)] = []
        func shows(_ v: NSView) -> Bool {
          var opacity: Float = 1
          var view: NSView? = v
          while let current = view, current !== w.contentView {
            if current.isHidden { return false }
            opacity *= current.layer?.opacity ?? Float(current.alphaValue)
            view = current.superview
          }
          return opacity > 0.05
        }
        func walk(_ v: NSView) {
          if v.isHidden { return }
          if let button = v as? TopBarButton {
            let frame = button.convert(button.bounds, to: nil)
            if area.intersects(frame), frame.width > 1, shows(button) {
              found.append((button.accessibilityIdentifier(), frame))
            }
            return
          }
          for sub in v.subviews { walk(sub) }
        }
        w.contentView.map(walk)
        return found.sorted { $0.frame.minX < $1.frame.minX }
      }
      @MainActor func describe(_ controls: [(id: String, frame: NSRect)]) -> String {
        controls.map { String(format: "%@ %.0f,%.0f", $0.id.replacingOccurrences(of: "topbar.", with: ""), $0.frame.minX, height - $0.frame.maxY) }
          .joined(separator: " | ")
      }

      let cases = [SidebarPlacement.right, .left].flatMap { side in ["button", "shortcut"].map { (side, $0) } }
      for (side, how) in cases {
        let file = "\(side.rawValue)-\(how)"
        let way = "\(side.rawValue), \(how)"
        let onRight = side == .right
        func x(_ inFromEdge: CGFloat) -> CGFloat { onRight ? windowWidth - inFromEdge : inFromEdge }
        // Docked, the address in it; then collapsed, which enters Focus.
        if app.focus.focusMode { app.setFocusMode(false) }
        if app.sidebarPlacement != side { app.sidebarPlacement = side }
        app.setBoolPreference(.addressBarInSidebar, true)
        app.setLeftPanel(showing: true, floating: false)
        try await ctx.waitUntil("\(way): docked, the address in it", timeout: 4) {
          app.showsSidebarAddress && layout.showLeftPanel && !layout.leftPanelFloatingEnabled && still()
        }
        env.run(.toggleLeftPanel)
        try await ctx.waitUntil("\(way): collapsing enters Focus", timeout: 4) {
          app.focus.focusMode && !layout.showLeftPanel && still()
        }
        // Shown as its edge shows it (after a 50 ms rest there).
        for _ in 0..<3 where !layout.showLeftPanel {
          await E2EInput.hover(to: NSPoint(x: x(0.5), y: height / 2), in: w)
          _ = await ctx.poll(timeout: 0.6) { layout.showLeftPanel }
        }
        if !layout.showLeftPanel {
          ctx.log("\(way): the edge didn't reveal it (the window isn't key?): shown as the edge does")
          withAppAnimation(.fastSnap) { layout.showLeftPanel = true }
          app.updateMouseShield()
        }
        // The pointer on the panel keeps it open.
        await E2EInput.hover(to: NSPoint(x: x(inset + width / 2), y: height / 2), in: w)
        // The sidebar's two top rows (the stoplights' and navigation's), across the docked column and the panel.
        let area = NSRect(x: onRight ? windowWidth - width - inset : 0, y: height - 96, width: width + inset, height: 96)
        // In, not only shown: a slide that hasn't started yet is still, too.
        do {
          try await ctx.waitUntil("\(way): the panel is in, its slide over, the pin button in its top row", timeout: 3) {
            layout.showLeftPanel && app.focus.focusMode && still() && drawn(in: area).contains { $0.id == "topbar.sidebarToggle" }
          }
        } catch {
          ctx.log("\(way): drawn in its top rows: \(describe(drawn(in: area)))")
          throw error
        }
        let panelButton = try ctx.unwrap(view { $0.accessibilityIdentifier() == "topbar.sidebarToggle"
          && sequence(first: $0, next: \.superview).contains { $0 is PanelHeader } }.map { $0.convert($0.bounds, to: nil) },
          "\(way): the panel's pin button")
        let before = drawn(in: area)
        ctx.log("\(way): revealed: \(describe(before))")
        ctx.capture(w, "pin-\(file)-revealed")

        let stream = E2EWindowStream.isAvailable ? try? await E2EWindowStream.start(w, maxFrames: 150) : nil
        if let stream {
          ctx.onCleanup { _ = await stream.stop() }
          // Its frames only go in the attachments: none yet isn't a failure.
          _ = await ctx.poll(timeout: 3) { stream.frameCount > 0 }
        }
        let taken = PinSamples()
        // After Core Animation's commit in the same turn (its observer's order is 2000000), so the turn's changes are in.
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 2_000_001) { _, _ in
          MainActor.assumeIsolated { taken.list.append((ProcessInfo.processInfo.systemUptime, drawn(in: area))) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        let t0 = ProcessInfo.processInfo.systemUptime
        if how == "button" {
          await E2EInput.click(at: NSPoint(x: panelButton.midX, y: panelButton.midY), in: w)
        } else {
          env.run(.toggleLeftPanel)
        }
        do {
          try await ctx.waitUntil("\(way): pinned, out of Focus", timeout: 2) {
            !app.focus.focusMode && layout.showLeftPanel && !layout.leftPanelFloatingEnabled
          }
          try await ctx.waitUntil("\(way): the dock's motion is over", timeout: 3) {
            (onRight ? abs(sidebar.frame.maxX - windowWidth) : abs(sidebar.frame.minX)) <= 0.5 && still()
          }
          await ctx.sleep(0.1)  // a last sample past the motion's end
        } catch {
          CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
          throw error
        }
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
        let samples = taken.list
        let settled = drawn(in: area)
        ctx.log("\(way): landed: \(describe(settled))")
        ctx.capture(w, "pin-\(file)-landed")

        // Each sample against the landed controls: the same ones, each within the 4 pt the column moves to the edge.
        var lines: [String] = [], off: [String] = [], worst: CGFloat = 0
        for (i, sample) in samples.enumerated() {
          let ms = (sample.time - t0) * 1000
          lines.append(String(format: "%7.1fms %@", ms, describe(sample.controls)))
          let same = sample.controls.map(\.id).sorted() == settled.map(\.id).sorted()
          var drift: CGFloat = 0
          if same {
            for id in Set(settled.map(\.id)) {
              let now = sample.controls.filter { $0.id == id }.map(\.frame), end = settled.filter { $0.id == id }.map(\.frame)
              for (a, b) in zip(now, end) { drift = max(drift, abs(a.midX - b.midX), abs(a.midY - b.midY)) }
            }
            worst = max(worst, drift)
          }
          if !same || drift > 4.5 { off.append(String(format: "#%d at %.0fms: %@", i, ms, describe(sample.controls))) }
        }
        ctx.attach(Data(lines.joined(separator: "\n").utf8), name: "pin-\(file)-samples.txt", allowedWhenPrivate: true)
        ctx.log(String(format: "%@: %d samples, %d off, largest drift %.1f pt", way, samples.count, off.count, worst))
        ctx.expect(samples.count >= 10, "\(way): sampled through the dock", "\(samples.count)")
        ctx.expect(settled.contains { $0.id == "topbar.sidebarToggle" }, "\(way): the collapse button is in the sidebar's top row",
                   describe(settled))
        ctx.expect(off.isEmpty, "\(way): its top rows' controls stay where they are, once each, from the press until it lands",
                   "landed \(describe(settled)); \(off.count) of \(samples.count) samples off, first \(off.prefix(3).joined(separator: "; "))")

        // What the window server showed: the sidebar's top corner on each frame (for a before/after look).
        if let stream {
          let frames = await stream.stop().filter { $0.contentScale == 1 && $0.time >= t0 - 0.05 }
          let corner = NSRect(x: onRight ? windowWidth - width - inset - 40 : 0, y: 0, width: width + inset + 40, height: 100)
          for (i, frame) in frames.enumerated() {
            let scale = CGFloat(frame.image.width) / w.frame.width
            if let part = frame.image.cropping(to: CGRect(x: corner.minX * scale, y: corner.minY * scale, width: corner.width * scale,
                                                          height: corner.height * scale).integral),
               let png = E2ECapture.pngData(part) {
              ctx.attach(png, name: String(format: "pin-%@-%03d-%.0fms.png", file, i, (frame.time - t0) * 1000))
            }
          }
        }
      }
    }

    // The floating panel's inner edge is the docked column's divider: the same pill (inside the panel, against its edge),
    // live with the pointer, the same narrowest and widest, the same width (the docked column's when it comes out, the
    // column keeps the panel's when it docks). Its outer half on the page keeps the panel out, and the press holds the
    // panel out wherever the drag takes the pointer: the edge reveal hears a pointer off the panel mid-drag (the window's
    // mouse exit comes in a drag too; a posted move stands for it here) and the panel stays, past the hover's 100 ms.
    // In front: a drag in an inactive window only brings it forward, and the edge reveal listens only in the key window.
    s.test("floating sidebar: dragging the panel's inner edge resizes it live and keeps it out mid-drag, at the docked column's width (left or right)",
           timeout: 120, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      if app.layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
      let layout = app.layout
      _ = try await ctx.workspace(d, "Floating Resize", tree: [("a", []), ("b", [])])
      try await ctx.env.ensureForeground(w)
      let sidebarLayout = E2ESidebarLayout(layout)
      ctx.onCleanup { sidebarLayout.restore(layout) }
      let placement = app.sidebarPlacement
      ctx.onCleanup { app.sidebarPlacement = placement }
      let content = try ctx.unwrap(w.contentView, "content view")
      let (height, windowWidth) = (content.bounds.height, content.bounds.width)
      let inset = ShellGeometry.floatingSidebarInset
      @MainActor func divider() -> NSRect? { E2EViewFrames.frame("sidebar.divider", in: w) }
      @MainActor func pill() -> NSRect? { E2EViewFrames.frame("sidebar.dividerPill", in: w) }
      @MainActor func dragging() -> NSRect? { E2EViewFrames.frame("sidebar.dividerPill.dragging", in: w) }
      @MainActor func out() -> Bool { layout.showLeftPanel && layout.leftPanelFloatingEnabled }
      let scheme = app.preferences.colorScheme
      ctx.onCleanup {
        app.preferences.colorScheme = scheme
        app.updatePalette()
      }

      // The left in the light theme, the right in the dark one (both looks in the captures).
      for side in [SidebarPlacement.left, .right] {
        let onRight = side == .right
        if app.sidebarPlacement != side { app.sidebarPlacement = side }
        app.preferences.colorScheme = onRight ? .dark : .light
        app.updatePalette()
        /// Window x for `inFromEdge` points in from the sidebar's edge of the window.
        func x(_ inFromEdge: CGFloat) -> CGFloat { onRight ? windowWidth - inFromEdge : inFromEdge }
        /// Toward the page by `dx` (the panel widens).
        func outward(_ point: NSPoint, _ dx: CGFloat, dy: CGFloat = 0) -> NSPoint {
          NSPoint(x: point.x + (onRight ? -dx : dx), y: point.y + dy)
        }
        // Docked at the default width, then hidden: the floating sidebar.
        layout.leftPanelFloatingEnabled = false
        layout.showLeftPanel = true
        layout.leftPanelWidth = Metrics.sidebarDefaultWidth
        app.setLeftPanel(showing: false, floating: true)
        try await ctx.waitUntil("\(side): hidden", timeout: 3) { !layout.showLeftPanel && layout.leftPanelFloatingEnabled }
        try await self.windowAtRest(ctx, "\(side): hidden, settled", in: w)
        for _ in 0..<3 where !layout.showLeftPanel {
          await E2EInput.hover(to: NSPoint(x: x(0.5), y: height / 2), in: w)
          _ = await ctx.poll(timeout: 0.6) { layout.showLeftPanel }
        }
        try await ctx.waitUntil("\(side): the edge reveals the panel", timeout: 2) { out() }
        await E2EInput.hover(to: NSPoint(x: x(inset + Metrics.sidebarDefaultWidth / 2), y: height / 2), in: w)
        try await ctx.waitUntil("\(side): the panel, at the docked column's width, has the divider on its edge", timeout: 3) {
          divider().map { abs($0.midX - x(inset + Metrics.sidebarDefaultWidth)) < 0.5 && $0.height > 200 } == true
        }
        try await self.windowAtRest(ctx, "\(side): the panel out, settled", in: w)
        let edge = try ctx.unwrap(divider(), "the panel's divider")

        // The left side's hover and drags, filmed (the window stream, as the docking test's) for a look: its frames go in
        // the artifacts, the sidebar's side of the window, with their times.
        let stream = onRight ? nil : try? await E2EWindowStream.start(w, maxFrames: 400, within: 3)
        if let stream { ctx.onCleanup { _ = await stream.stop() } }
        let filmStart = ProcessInfo.processInfo.systemUptime
        // Hovered: the pill, inside the panel against its edge, under the pointer. On the edge's outer half (on the
        // page), past the hover's 100 ms, the panel is still out.
        let y = edge.midY
        await E2EInput.hover(to: NSPoint(x: edge.midX, y: y), in: w)
        await E2EInput.hover(to: outward(NSPoint(x: edge.midX, y: y), 3), in: w)
        _ = await ctx.poll(timeout: 2) { pill() != nil }
        _ = await ctx.poll(timeout: 0.3) { !out() }
        ctx.capture(w, "floating-divider-hover-\(side.rawValue)")
        ctx.expect(out(), "\(side): the pointer on the edge's outer half keeps the panel out")
        if let pill = pill() {
          ctx.expect(abs((onRight ? pill.minX : pill.maxX) - edge.midX) < 0.5 && abs(pill.width - 6) < 0.5
                       && abs(pill.midY - y) < 1, "\(side): the 6 pt pill is inside the panel against its edge, at the pointer",
                     "pill \(pill), edge \(edge.midX), pointer y \(y)")
        } else {
          ctx.expect(false, "\(side): hovering the panel's edge shows the pill")
        }

        // Narrower by 60: the pill accent under the pointer, the panel's edge with the pointer.
        let start = outward(NSPoint(x: edge.midX, y: y), -2)
        let seen = Seen()
        await E2EInput.drag(from: start, to: outward(start, -60, dy: -30), in: w, duration: 0.45, holdAtEnd: 0.2) { step, point in
          guard step == 40, seen.pill == nil else { return }
          // This step's move laid out: the panel's edge 2 pt past the pointer, where the press was.
          let edgeX = outward(point, 2).x
          _ = await ctx.poll(timeout: 1) { dragging() != nil && divider().map { abs($0.midX - edgeX) < 1 } == true }
          seen.pill = dragging()
          seen.pointer = point
          seen.edge = divider()?.midX
          ctx.capture(w, "floating-divider-dragging-\(side.rawValue)")
        }
        ctx.log("\(side), narrower: pointer \(seen.pointer), pill \(String(describing: seen.pill)), edge \(String(describing: seen.edge))")
        ctx.expect(seen.pill.map { abs($0.midY - seen.pointer.y) < 3 } == true, "\(side): while dragging the accent pill is under the pointer")
        ctx.expect(seen.edge.map { abs($0 - outward(seen.pointer, 2).x) < 1 } == true,
                   "\(side): while dragging the panel's edge follows the pointer", "edge \(String(describing: seen.edge)), pointer \(seen.pointer.x)")
        try await ctx.waitUntil("\(side): released, the width is 60 pt narrower", timeout: 3) {
          abs(layout.savedLeftPanelWidth - (Metrics.sidebarDefaultWidth - 60)) < 2 && app.sidebar.liveResizeWidth == nil
        }
        ctx.expect(out(), "\(side): the panel is still out after the drag")

        // Wider, past the widest and well onto the page: the panel stays out at every step, a move off it mid-drag
        // included, and the release springs back to the widest.
        try await self.windowAtRest(ctx, "\(side): the narrower panel settled", in: w)
        let wideEdge = try ctx.unwrap(divider(), "the narrower panel's divider")
        let wideStart = outward(NSPoint(x: wideEdge.midX, y: y), -2)
        let offPanel = outward(wideStart, 160, dy: 80)
        seen.hidden = []
        await E2EInput.drag(from: wideStart, to: offPanel, in: w, duration: 0.45, holdAtEnd: 0.2) { step, point in
          if !out() || !layout.sidebarVisible { seen.hidden.append(step) }
          guard step == 50 else { return }
          if let move = E2EInput.mouseEvent(.mouseMoved, at: point, in: w) { E2EInput.dispatch(move, via: .send) }
          await ctx.sleep(0.25)  // the drag held off the panel a moment
          if !out() { seen.hidden.append(step) }
          ctx.capture(w, "floating-divider-past-widest-\(side.rawValue)")
        }
        ctx.expect(seen.hidden.isEmpty, "\(side): the panel stays out through the drag, the pointer off it included",
                   "hidden at steps \(seen.hidden)")
        try await ctx.waitUntil("\(side): released past the widest, it springs back to it", timeout: 3) {
          abs(layout.savedLeftPanelWidth - Metrics.sidebarMaxWidth) < 0.5 && app.sidebar.liveResizeWidth == nil
        }
        ctx.expect(out(), "\(side): released off the panel, it's still out until the pointer next moves")
        if let stream {
          await ctx.sleep(0.3)  // the film's post-roll
          let frames = await stream.stop().filter { $0.time >= filmStart }
          var times: [String] = []
          for (i, frame) in frames.enumerated() {
            let scale = CGFloat(frame.image.width) / w.frame.width
            let crop = CGRect(x: 0, y: 0, width: min(CGFloat(frame.image.width), 560 * scale), height: CGFloat(frame.image.height))
            guard let part = frame.image.cropping(to: crop.integral), let png = E2ECapture.pngData(part) else { continue }
            ctx.attach(png, name: String(format: "film-left-%03d.png", i))
            times.append(String(format: "film-left-%03d.png %.4f", i, frame.time - filmStart))
          }
          ctx.attach(Data(times.joined(separator: "\n").utf8), name: "film-left-times.txt", allowedWhenPrivate: true)
          ctx.log("left: \(frames.count) frames filmed")
        }

        // Narrower past the narrowest: it springs back to it, still out (the docked column would close).
        await E2EInput.hover(to: NSPoint(x: x(inset + Metrics.sidebarMaxWidth / 2), y: y), in: w)
        try await ctx.waitUntil("\(side): the widest panel's divider", timeout: 3) {
          divider().map { abs($0.midX - x(inset + Metrics.sidebarMaxWidth)) < 0.5 } == true
        }
        let narrowEdge = try ctx.unwrap(divider(), "the widest panel's divider")
        let narrowStart = outward(NSPoint(x: narrowEdge.midX, y: y), -2)
        await E2EInput.drag(from: narrowStart, to: outward(narrowStart, -(Metrics.sidebarMaxWidth - Metrics.sidebarMinWidth + 60)),
                            in: w, duration: 0.45, holdAtEnd: 0.2)
        try await ctx.waitUntil("\(side): released under the narrowest, it springs back to it", timeout: 3) {
          abs(layout.savedLeftPanelWidth - Metrics.sidebarMinWidth) < 0.5 && app.sidebar.liveResizeWidth == nil
        }
        ctx.expect(out(), "\(side): released under the narrowest, the panel is still out")

        // Docked: the column keeps the panel's width.
        app.setLeftPanel(showing: true, floating: false)
        try await ctx.waitUntil("\(side): docked at the panel's width", timeout: 3) {
          !layout.leftPanelFloatingEnabled && layout.showLeftPanel && abs(layout.leftPanelWidth - Metrics.sidebarMinWidth) < 0.5
            && E2EViewFrames.frame("sidebar", in: w).map { abs($0.width - Metrics.sidebarMinWidth) < 0.5 } == true
        }
      }
    }
  }
}
