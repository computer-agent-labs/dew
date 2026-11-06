import AppKit
import DewCore

/// Found (2026-10-29): macOS 27 draws popovers with near-pill corners and a soft tip made for a flat edge, so the
/// 35 pt tooltips beside a control wobbled where the tip met the round end, and a tooltip pushed along by the screen's
/// edge got its tip on the corner as a blob. Tooltips now draw their own bubble (`TopBarToolTipWindow`): the update
/// card's corners, a soft tip on the flat part of the edge facing the control (beside a control too), and at the
/// screen's edge the corner itself is the tip.
extension UISuites {
  func addToolTipTests(_ s: E2ESuite) {
    // Hover only: runs in background mode too (`E2EVirtualPointer`), without the screen captures (the screen is the user's
    // desktop there).
    s.test("tooltips: own bubble below, above and beside; the tip on the flat edge, the corner as the tip at the screen's edge",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let t = try await ctx.workspace(d, "Tips", tree: [("a", [])])
      try await ctx.clickRow(d, w, t["a"])
      try await ctx.env.ensureForeground(w)
      let startFrame = w.frame
      ctx.onCleanup { w.setFrame(startFrame, display: true) }

      @MainActor func shown() -> TopBarToolTipWindow? {
        w.childWindows?.compactMap { $0 as? TopBarToolTipWindow }.first { $0.isVisible && $0.alphaValue > 0.9 }
      }
      /// Hovers `control` (window points), waits for its tooltip and saves the screen around both.
      @MainActor func hover(_ label: String, _ control: NSRect) async throws -> (TopBarToolTipLayout, NSRect) {
        // Away first, over the page (no tooltips there).
        await E2EInput.hover(to: NSPoint(x: w.frame.width * 0.6, y: w.frame.height * 0.5), in: w)
        try await ctx.waitUntil("\(label): no tooltip before", timeout: 3) { shown() == nil }
        await E2EInput.hover(to: NSPoint(x: control.midX, y: control.midY), in: w)
        try await ctx.waitUntil("\(label): its tooltip shows", timeout: 3) { shown()?.layout != nil }
        await ctx.sleep(0.2)
        let tip = try ctx.unwrap(shown(), "\(label) tooltip")
        let layout = try ctx.unwrap(tip.layout, "\(label) layout")
        // The bubble is the frame's colour, so its text follows the frame's scheme (the top bar turns light under a
        // light page; its tooltip's text was dark on the dark bubble).
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        ctx.expect(tip.effectiveAppearance.isDark == (app.palette.resolvedColorScheme == .dark),
                   "\(label): the text follows the frame's scheme", "\(tip.effectiveAppearance.name.rawValue), frame \(app.palette.resolvedColorScheme)")
        let onScreen = w.convertToScreen(control)
        ctx.log("\(label): control \(onScreen), bubble \(tip.frame), side \(layout.side), tip \(layout.tip)")
        if let image = E2ECapture.screenImage(in: onScreen.union(tip.frame).insetBy(dx: -24, dy: -24)), let png = E2ECapture.pngData(image) {
          ctx.attach(png, name: "tooltip-\(E2EContext.slug(label)).png", allowedWhenPrivate: E2EPrivacy.keepsCaptures)
        }
        return (layout, onScreen)
      }

      // Below a top bar button: a soft tip under the button's middle.
      let split = try await ctx.visibleControl("topbar.splitScreen", in: w, "split screen button")
      var (layout, control) = try await hover("top bar", split)
      ctx.expect(layout.side == .top && layout.frame.maxY <= control.minY + 1, "the top bar's tooltip is below its button", "\(layout)")
      if case .centered(let c) = layout.tip {
        ctx.expect(abs(layout.frame.minX + TopBarToolTipMetrics.outline + c - control.midX) < 1, "its tip points at the button's middle", "\(layout)")
      } else {
        ctx.expect(false, "the top bar's tooltip has a soft tip", "\(layout.tip)")
      }

      // The same button against the screen's right edge: the bubble stops at the edge and its corner is the tip.
      let screen = try ctx.unwrap(w.screen ?? NSScreen.main, "screen").visibleFrame
      w.setFrameOrigin(NSPoint(x: w.frame.minX + (screen.maxX - 14) - control.midX, y: w.frame.minY))
      await ctx.sleep(0.3)
      let pushed = try await ctx.visibleControl("topbar.splitScreen", in: w, "split screen button at the screen's edge")
      (layout, control) = try await hover("top bar at the screen's edge", pushed)
      ctx.expect(layout.tip == .corner(atEnd: true), "at the screen's edge the bubble's corner is its tip", "\(layout.tip)")
      ctx.expect(layout.frame.maxX <= screen.maxX, "the bubble stays on screen", "\(layout.frame) screen \(screen)")
      w.setFrame(startFrame, display: true)
      await ctx.sleep(0.3)

      // Beside a workspace tile: on the tile's right, its tip at the tile's middle
      // (tooltips beside a control get a tip too; a 35 pt side just fits one).
      let tile = try await ctx.visibleWorkspaceTile(d, w, try ctx.unwrap(d.e2eCurrentWorkspaceID(), "workspace"))
      (layout, control) = try await hover("workspace tile", tile)
      // The anchor's 5 pt, as for every tooltip.
      let gap = layout.frame.minX + TopBarToolTipMetrics.outline - control.maxX
      ctx.expect(layout.side == .leading && gap >= 0 && gap <= 9, "the tile's tooltip is right by its right side", "gap \(gap), \(layout)")
      if case .centered(let c) = layout.tip {
        ctx.expect(abs(layout.frame.maxY - TopBarToolTipMetrics.outline - c - control.midY) < 1, "its tip points at the tile's middle", "\(layout)")
      } else {
        ctx.expect(false, "the tile's tooltip has a soft tip", "\(layout.tip)")
      }
      // Dragging the tile, pointer still over it: no hover change comes, and the tip rode along beside the ghost.
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      var duringDrag: (dragging: Bool, tip: Bool)?
      await E2EInput.drag(from: NSPoint(x: tile.midX, y: tile.midY), to: NSPoint(x: tile.midX, y: tile.midY - 14), in: w,
                          duration: 0.2) { step, _ in
        guard step == 24 else { return }
        await ctx.sleep(0.3)
        duringDrag = (app.sidebar.workspaceDrag != nil, shown() != nil)
      }
      ctx.expect(duringDrag?.dragging == true, "the tile is being dragged", "\(String(describing: duringDrag))")
      ctx.expect(duringDrag?.tip == false, "no tooltip while a tile is dragged", "\(String(describing: duringDrag))")
      await ctx.sleep(0.3)

      // Above the update card's Restart now, at the sidebar's bottom.
      // The crash note would take the card's place.
      let previousUpdate = app.readyUpdateVersion, previousNote = app.crashNote
      ctx.onCleanup {
        app.readyUpdateVersion = previousUpdate
        app.crashNote = previousNote
      }
      app.crashNote = nil
      app.readyUpdateVersion = "9.9.9"
      // It slides in from the bottom edge: in sight once it's in.
      try await ctx.waitUntil("the update card is in", timeout: 3) { E2EViewFrames.visibleFrame("sidebar.updateReady.restart", in: w) != nil }
      await ctx.sleep(0.3)
      let restart = try await ctx.visibleControl("sidebar.updateReady.restart", in: w, "Restart now")
      (layout, control) = try await hover("update card", restart)
      ctx.expect(layout.side == .bottom && layout.frame.minY >= control.maxY - 1, "the card's tooltip is above its button", "\(layout)")
    }
  }
}
