import AppKit
import DewCore

/// The floating sidebar comes out as a panel over the page instead of moving it (`SidebarContainer`,
/// `ShellGeometry.sidebarPanel`). Revealed from hidden,
/// collapsed or in focus mode, by the left edge or the override key: the page stays where it is on every frame, the
/// panel shows over it 4 pt in from the window's edges, a click on the panel stays in it, and the page beside it still
/// takes clicks. The page is the red fixture (a red band at its top), read under the panel and beside it.
///
/// Everything in the sidebar moves with it (the applets mustn't land in place before the panel slides in, as when the
/// sidebar was rebuilt on each peek and the applets' lazy grid skipped its insertion transition): with two
/// applets, the applets and the workspace title keep their place in the panel on every frame of the reveal. Hidden,
/// the panel is past the window's left edge (it stays mounted). Hiding a docked sidebar slides the column out as it is,
/// never turning into the panel's size on the way.
extension UISuites {
  func addFloatingSidebarPanelTests(_ s: E2ESuite) {
    // In front: the override key reveals the sidebar only while Dew is the active app (in background mode it passed only
    // while macOS had made the app active by accident; E2EBackgroundFront).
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
      // Tiles in the applets' grid (removed afterwards; never ones that were there before).
      let appletsBefore = Set(app.library.allApplets.map(\.id))
      ctx.onCleanup { UISuites.removeApplets(app, except: appletsBefore) }
      for path in ["/theme/green.html", "/theme/blue.html"] where app.actions.appletPlacesLeft >= 1 {
        _ = app.actions.addApplet(url: try ctx.fixture(path), open: false)
      }
      try await ctx.waitUntil("an applet tile shows", timeout: 3) { E2EViewFrames.frame("applets.tile.0", in: w) != nil }
      let (floating, shown) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel)
      defer {
        env.setOverrideMode(false)
        if app.focus.focusMode { app.setFocusMode(false) }
        app.setLeftPanel(showing: shown, floating: floating)
      }
      let height = try ctx.unwrap(w.contentView, "content view").bounds.height
      /// With the edge: a real hover reveal (and hide) needs the window key; a background run sets what it sets.
      let edgeWorks = w.isKeyWindow && !E2EBackground.enabled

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
        await ctx.sleep(settle)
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
          await ctx.sleep(1.2)
        } else if let docked = sidebar(), !layout.leftPanelFloatingEnabled, layout.showLeftPanel {
          // Hiding the docked column: it slides out at its own size; it never takes the panel's on the way.
          final class Sizes { var samples = 0; var off = 0; var seen = Set<String>() }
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
          await ctx.sleep(1.2)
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
        // applets and the workspace title are in the sidebar once it has the panel's size (a sidebar hidden from docked
        // swaps to it at the start, off screen); anything that doesn't move with it shows up as a change.
        final class Moves { var worst: CGFloat = 0; var samples = 0; var parts: [String: CGPoint] = [:]; var drift: CGFloat = 0; var driftPart = "" }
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
              await ctx.sleep(0.12)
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
        let underColour = try band(after, x: under, "under the panel"), besideColour = try band(after, x: beside, "beside the panel")
        ctx.log("\(mode): under the panel \(underColour), beside it \(besideColour)")
        ctx.expect(!underColour.close(to: red, tolerance: 60), "\(mode): the panel covers the page's band", "\(underColour)")
        if focusMode {
          // Holding the override key also dims the page.
          ctx.expect(besideColour.r > 100 && besideColour.r > 3 * max(besideColour.g, besideColour.b),
                     "\(mode): beside the panel the page shows, dimmed while the key is held", "\(besideColour)")
        } else {
          ctx.expect(besideColour.close(to: red, tolerance: 40), "\(mode): beside the panel the page shows as before", "\(besideColour)")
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
          await ctx.sleep(0.4)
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
        await ctx.sleep(0.8)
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
      await ctx.sleep(0.8)
      workspace.liveState.editingAttribute = .settings
      await ctx.sleep(0.8)
      ctx.expect(popover() == nil, "hidden: no popover yet", popover().map { NSStringFromRect($0.frame) } ?? "")
      withAppAnimation(.fastSnap) { layout.showLeftPanel = true }
      try await ctx.waitUntil("shown: Workspace Settings opens", timeout: 3) { popover() != nil }
      await ctx.sleep(0.4)
      let title = try ctx.unwrap(E2EViewFrames.frame("sidebar.workspaceTitle", in: w), "workspace title")
      let titleOnScreen = w.convertToScreen(title)
      let frame = try ctx.unwrap(popover(), "popover").frame
      ctx.log("title \(NSStringFromRect(titleOnScreen)), popover \(NSStringFromRect(frame))")
      ctx.expect(frame.minX >= titleOnScreen.maxX - 20 && frame.minX <= titleOnScreen.maxX + 40,
                 "the popover opens beside the title on screen", "popover x \(frame.minX), title right edge \(titleOnScreen.maxX)")
      ctx.expect(layout.showingLeftPanelPopover, "it holds the sidebar open")
    }
  }
}
