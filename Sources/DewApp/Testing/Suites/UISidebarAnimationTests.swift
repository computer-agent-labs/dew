import AppKit
import DewCore

/// UI track: sidebar rows move on the render server (layer slides, not frame-by-frame view moves). A reordered row must
/// be drawn between its old and new places while the 0.1 s slide runs, and at its new place afterwards — a wrong sign
/// or coordinate space would show it beyond the new place, or jumping. Checked on the screen image (the highlighted
/// active row), so it covers what the user sees.
extension UISuites {
  func addSidebarAnimationTests(_ s: E2ESuite) {
    s.test("sidebar: a reordered row slides from its old place to its new one", requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try ctx.require(app.preferences.enableAnimations, "animations enabled")
      let t = try await ctx.workspace(d, "Slide", tree: [("a", []), ("b", []), ("c", []), ("d", []), ("e", [])])
      // The first row moves below the fourth (three rows down).
      let movedID = t.order[0], belowID = t.order[3]
      let a = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: movedID)!), "moved tab")
      let dTab = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: belowID)!), "target tab")
      try await ctx.clickRow(d, w, movedID)
      try await ctx.waitUntil("moved tab active", timeout: 3) { d.e2eActiveTabID() == movedID }
      await ctx.sleep(0.4)
      let old = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: movedID), "moved row")
      let target = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: belowID), "target row")
      // Window coordinates (bottom-left origin) → top-left for the captured image.
      let height = w.frame.height
      let x = old.minX + old.width * 0.6
      @MainActor func topY(_ r: NSRect) -> CGFloat { height - r.midY }
      guard let before = E2ECapture.windowImage(w) else { try ctx.skip("window capture unavailable") }
      let scale = CGFloat(before.width) / w.frame.width
      let active = try ctx.unwrap(E2ECapture.pixel(before, atTopLeftPoint: CGPoint(x: x, y: topY(old)), scale: scale), "active pixel")
      let normal = try ctx.unwrap(E2ECapture.pixel(before, atTopLeftPoint: CGPoint(x: x, y: topY(target)), scale: scale), "normal pixel")
      try ctx.require(!active.close(to: normal, tolerance: 6), "the active row is distinguishable", "\(active) vs \(normal)")
      /// Top-left y of the highlighted row's centre in `image`, scanning the column from above the old row to well
      /// below the new one (nil when not found).
      @MainActor func highlightCentre(_ image: CGImage) -> CGFloat? {
        var hits: [CGFloat] = []
        var y = topY(old) - 30
        while y < topY(target) + 160 {
          if let p = E2ECapture.pixel(image, atTopLeftPoint: CGPoint(x: x, y: y), scale: scale) {
            let da = abs(p.r - active.r) + abs(p.g - active.g) + abs(p.b - active.b)
            let dn = abs(p.r - normal.r) + abs(p.g - normal.g) + abs(p.b - normal.b)
            if da < dn { hits.append(y) }
          }
          y += 2
        }
        guard !hits.isEmpty else { return nil }
        return hits.reduce(0, +) / CGFloat(hits.count)
      }
      // Move "a" below "d" (3 rows down) through the normal use case; the list animates the change.
      app.actions.moveTab(a, relativeTo: dTab, isAbove: false)
      try await ctx.waitUntil("list shows the new order", timeout: 2, poll: 0.002) {
        (d.e2eSidebarRowFrame(tabID: movedID)?.minY ?? .greatestFiniteMagnitude) < old.minY - 1
      }
      let t0 = CACurrentMediaTime()
      let first = try ctx.unwrap(E2ECapture.windowImage(w), "capture at the start of the slide")
      await ctx.sleep(max(0, 0.045 - (CACurrentMediaTime() - t0)))
      let during = try ctx.unwrap(E2ECapture.windowImage(w), "capture during the slide")
      let tDuring = (CACurrentMediaTime() - t0) * 1000
      await ctx.sleep(0.3)
      let after = try ctx.unwrap(E2ECapture.windowImage(w), "capture after the slide")
      let now = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: movedID), "moved row after the move")
      let yFirst = highlightCentre(first), yDuring = highlightCentre(during), yAfter = highlightCentre(after)
      ctx.log("moved row: old centre y \(topY(old)), new \(topY(now)); highlight at start \(yFirst.map { "\($0)" } ?? "-"), at \(Int(tDuring)) ms \(yDuring.map { "\($0)" } ?? "-"), after \(yAfter.map { "\($0)" } ?? "-")")
      ctx.expect(yFirst.map { $0 >= topY(old) - 4 && $0 <= topY(now) + 4 } ?? false,
                 "at the start of the slide the row is drawn between its old and new places", "\(String(describing: yFirst))")
      ctx.expect(yDuring.map { $0 >= topY(old) - 4 && $0 <= topY(now) + 4 } ?? false,
                 "during the slide the row is drawn between its old and new places", "\(String(describing: yDuring))")
      ctx.expect(yAfter.map { abs($0 - topY(now)) <= 6 } ?? false, "after the slide the row is at its new place", "\(String(describing: yAfter))")
      if let yDuring { ctx.metric("ui.slide_progress_at_first_capture", Double((yDuring - topY(old)) / max(1, topY(now) - topY(old))), unit: "ratio") }
    }

    s.test("drag: the split-screen drop target fades in over the main card and fades out after the drop", requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try ctx.require(!app.rightPanel.showing, "split screen closed (hover mode)")
      let t = try await ctx.workspace(d, "Hover", tree: [("a", []), ("b", []), ("c", [])])
      try await ctx.clickRow(d, w, t.order[0])
      await ctx.sleep(0.4)
      let src = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: t.order[1]), "row")
      let height = w.frame.height
      guard let before = E2ECapture.windowImage(w) else { try ctx.skip("window capture unavailable") }
      let scale = CGFloat(before.width) / w.frame.width
      let g = await E2EDragGesture.begin(at: NSPoint(x: src.minX + src.width * 0.3, y: src.midY), in: w)
      await g.move(to: NSPoint(x: g.position.x + 12, y: g.position.y - 14), duration: 0.06)
      try await ctx.waitUntil("drag started", timeout: 2) { d.e2eDragProjection() != nil }
      let target = try await { () async throws -> NSRect in
        try await ctx.waitUntil("drop target registered", timeout: 2) { d.e2eSplitDropTargetFrame() != nil }
        return try ctx.unwrap(d.e2eSplitDropTargetFrame(), "drop target frame")
      }()
      await ctx.sleep(0.35)   // fade-in done
      let shown = try ctx.unwrap(E2ECapture.windowImage(w), "capture during the drag")
      ctx.attach(E2ECapture.pngData(shown) ?? Data(), name: "hover-drop-target.png")
      await g.release()
      try await ctx.waitUntil("drag ended", timeout: 2) { d.e2eDragProjection() == nil }
      await ctx.sleep(0.4)   // fade-out done
      let after = try ctx.unwrap(E2ECapture.windowImage(w), "capture after the drop")
      // Sample the drop target's middle (between the icon and the edges) in the three captures.
      let p = CGPoint(x: target.midX, y: height - (target.minY + target.height * 0.3))
      let b = E2ECapture.pixel(before, atTopLeftPoint: p, scale: scale), s1 = E2ECapture.pixel(shown, atTopLeftPoint: p, scale: scale)
      let a = E2ECapture.pixel(after, atTopLeftPoint: p, scale: scale)
      ctx.log("drop target \(target): before \(b.map(\.description) ?? "-"), during \(s1.map(\.description) ?? "-"), after \(a.map(\.description) ?? "-")")
      ctx.expect(b != nil && s1 != nil && !(b!.close(to: s1!, tolerance: 4)), "the drop target is drawn during the drag")
      ctx.expect(b != nil && a != nil && b!.close(to: a!, tolerance: 6), "the drop target is gone after the drop")
      ctx.expect(w.contentView?.subviews.contains { String(describing: type(of: $0)).contains("PassiveHostingView") } == false,
                 "the faded-out drop target was removed from the window")
    }
  }
}
