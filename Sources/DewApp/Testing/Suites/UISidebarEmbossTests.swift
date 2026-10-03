import AppKit
import DewCore

/// The selected page's pill is embossed like an applet tile (`EmbossedEdges`): a thin light inside its top edge, a soft
/// shadow past its bottom and right edges and none above it. The shadow isn't cut off by the row (`NSTableRowView`
/// clips) or by the list's scroll view (it has room on its sides). Each check compares the same pixels with the page
/// selected and with another page selected, so the glass and what's behind it cancel out.
extension UISuites {
  func addSidebarEmbossTests(_ s: E2ESuite) {
    s.test("sidebar: the selected page is embossed like an applet tile (inner light, shadow past its bottom and right edges)",
           requires: [.shellDriver, .captures, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      // Compare shadows against the same frame colour. Magic changes it when the other page finishes loading.
      let previousScheme = app.preferences.colorScheme
      app.preferences.colorScheme = .light
      app.updatePalette()
      defer { app.preferences.colorScheme = previousScheme; app.updatePalette() }
      // Two rows apart, so the other page's own emboss is nowhere near the pixels read around this one.
      let t = try await ctx.workspace(d, "Emboss", tree: [("page", []), ("middle", []), ("other", [])])
      let page = try ctx.unwrap(UUID(uuidString: t["page"]).flatMap(app.library.tab(withID:)), "page")
      let other = try ctx.unwrap(UUID(uuidString: t["other"]).flatMap(app.library.tab(withID:)), "other page")
      if NSApp.isActive && !E2EBackground.enabled, let content = w.contentView {
        // The real pointer off the sidebar: a hovered row is tinted.
        await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)
      }
      try await ctx.waitUntil("no row hovered", timeout: 2) { app.currentWorkspace?.liveState.hoveringTab == nil }

      // Luminance around the page's pill (36 pt, 2 pt down its 40 pt row, as wide as the row), from one capture.
      struct Sample: CustomStringConvertible {
        var light, inside, above, below1, below25, right1: Double
        var values: [Double] { [light, inside, above, below1, below25, right1] }
        var description: String {
          String(format: "light %.1f inside %.1f above %.1f below %.1f / %.1f right %.1f", light, inside, above, below1, below25, right1)
        }
      }
      var last: Sample?, previous: Sample?
      @MainActor func sample() -> Sample? {
        guard let row = d.e2eSidebarRowFrame(tabID: page.id.uuidString), let image = E2ECapture.windowImage(w) else { return nil }
        let scale = CGFloat(image.width) / w.frame.width
        let top = w.frame.height - row.maxY + (Metrics.tabRowPitch - Metrics.tabPillHeight) / 2
        let bottom = top + Metrics.tabPillHeight, midY = top + Metrics.tabPillHeight / 2
        func lum(_ x: CGFloat, _ y: CGFloat) -> Double? {
          E2ECapture.pixel(image, atTopLeftPoint: CGPoint(x: x, y: y), scale: scale)
            .map { 0.299 * Double($0.r) + 0.587 * Double($0.g) + 0.114 * Double($0.b) }
        }
        guard let light = lum(row.midX, top + 0.25), let inside = lum(row.midX, top + 4), let above = lum(row.midX, top - 1),
              let below1 = lum(row.midX, bottom + 1), let below25 = lum(row.midX, bottom + 2.5),
              let right1 = lum(row.maxX + 1, midY) else { return nil }
        previous = last
        last = Sample(light: light, inside: inside, above: above, below1: below1, below25: below25, right1: right1)
        return last
      }
      /// A sample that matches `condition` and the one before it: nothing around the row is still changing (the new
      /// workspace's wallpaper cross-fade darkens the whole sidebar for a moment).
      @MainActor func settled(_ condition: (Sample) -> Bool) -> Bool {
        guard let s = sample(), let p = previous, condition(s) else { return false }
        return zip(s.values, p.values).allSatisfy { abs($0 - $1) < 1.5 }
      }

      app.actions.goToTab(page)
      ctx.expect(await ctx.poll(timeout: 3, interval: 0.15) { settled { $0.light - $0.inside >= 12 } },
                 "selected: a light inside the pill's top edge", "\(String(describing: last))")
      let selected = try ctx.unwrap(last, "sample while selected")
      ctx.capture(w, "emboss-selected")
      app.actions.goToTab(other)
      ctx.expect(await ctx.poll(timeout: 3, interval: 0.15) { settled { abs($0.light - $0.inside) < 6 } },
                 "another page selected: no light", "\(String(describing: last))")
      let unselected = try ctx.unwrap(last, "sample while another page is selected")
      ctx.log("selected: \(selected); unselected: \(unselected)")

      // The shadow, shifted down and right: darker than the same spot unselected (by a share of it: 11.5 % black in a light
      // sidebar, 45 % in a dark one). 1 pt right of the pill is past the rows' right edge, where the scroll view cut it
      // off; 2.5 pt below it is past the row's own 2 pt, where the row view cut it off.
      func darker(_ s: Double, than u: Double, by share: Double) -> Bool { u - s >= max(1.5, u * share) }
      ctx.expect(darker(selected.below1, than: unselected.below1, by: 0.03), "a shadow 1 pt below the pill", "\(selected) vs \(unselected)")
      ctx.expect(darker(selected.right1, than: unselected.right1, by: 0.03), "a shadow 1 pt right of the pill", "\(selected) vs \(unselected)")
      ctx.expect(darker(selected.below25, than: unselected.below25, by: 0.015), "…and 2.5 pt below it, in the next row",
                 "\(selected) vs \(unselected)")
      ctx.expect(abs(unselected.above - selected.above) < 4, "no shadow above the pill", "\(selected) vs \(unselected)")
    }
  }
}
