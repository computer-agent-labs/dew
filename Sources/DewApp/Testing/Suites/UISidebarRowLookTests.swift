import AppKit
import DewCore

/// A page row's pill is a button that triggers on a tap (`TabRowView.pillButton`), not a `ButtonStyle` button with
/// SwiftUI's press tracking, which the row never showed (it draws its own press) and which was about a quarter of each
/// row's layout in a workspace switch's frame. Same look, same clicks: the rows are drawn with each button in turn
/// (`TabRowView.pillPressTracking`, what `DEW_ROW_LAYOUT_OLD=1` sets) and compared, plain, selected, hovered and
/// loading; and a click, a ⌘-click and a double-click do what they did.
extension UISuites {
  func addSidebarRowLookTests(_ s: E2ESuite) {
    s.test("sidebar: a page row looks the same with its tap button as with the old button: plain, selected, hovered and loading",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.lockedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let shipped = TabRowView.pillPressTracking
      ctx.onCleanup { TabRowView.pillPressTracking = shipped }
      let t = try await ctx.workspace(d, "Row look", tree: [("a", []), ("b", []), ("c", [])])
      let other = try await ctx.workspace(d, "Row look other", tree: [("x", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let pageA = try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == t["a"] }, "page a")
      try await ctx.env.ensureForeground(w)
      let content = try ctx.unwrap(w.contentView, "content view")
      let away = NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY)
      @MainActor func hoveredID() -> String? { app.currentWorkspace?.liveState.hoveringTab?.id.uuidString }

      /// The row's pixels (its pill, the emboss's shadow beside it) in a capture of the window, as RGBA.
      @MainActor func row(_ id: String, _ name: String) async throws -> (pixels: [UInt8], width: Int, height: Int) {
        let f = try ctx.unwrap(await ctx.rowFrame(d, id), "row \(name)")
        let image = try ctx.unwrap(ctx.capture(w, name), "a capture of the window")
        let scale = CGFloat(image.width) / w.frame.width
        let bleed = TabListContainerView.bleed - 1
        let area = CGRect(x: (f.minX - bleed) * scale, y: (w.frame.height - f.maxY) * scale,
                          width: (f.width + 2 * bleed) * scale, height: f.height * scale).integral
        let crop = try ctx.unwrap(image.cropping(to: area), "row \(name) in the capture")
        let space = try ctx.unwrap(CGColorSpace(name: CGColorSpace.sRGB), "sRGB")
        var buf = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
        let cg = try ctx.unwrap(CGContext(data: &buf, width: crop.width, height: crop.height, bitsPerComponent: 8, bytesPerRow: crop.width * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), "bitmap")
        cg.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        return (buf, crop.width, crop.height)
      }

      /// The four states, drawn with the old button (`old`) or the tap one.
      @MainActor func draw(old: Bool) async throws -> [String: (pixels: [UInt8], width: Int, height: Int)] {
        let arm = old ? "old" : "new"
        TabRowView.pillPressTracking = old
        // The rows take it when they're given a cell: away to another workspace and back.
        await d.e2eSelectWorkspace(id: other.ws)
        try await ctx.waitUntil("the other workspace in front (\(arm))", timeout: 5) { app.currentWorkspace?.id.uuidString == other.ws }
        await d.e2eSelectWorkspace(id: t.ws)
        try await ctx.waitUntil("the workspace in front (\(arm))", timeout: 5) { app.currentWorkspace === workspace }
        await d.e2eSelectTab(id: t["a"])
        _ = try await ctx.readyBrowser(d, w, t["a"])
        await E2EInput.hover(to: away, in: w)
        try await ctx.waitUntil("no row hovered (\(arm))", timeout: 2) { hoveredID() == nil }
        await ctx.sleep(0.6)
        var out: [String: (pixels: [UInt8], width: Int, height: Int)] = [:]
        out["plain"] = try await row(t["b"], "row-plain-\(arm)")
        out["selected"] = try await row(t["a"], "row-selected-\(arm)")

        let c = try ctx.unwrap(await ctx.rowFrame(d, t["c"]), "row c")
        await E2EInput.hover(to: NSPoint(x: c.midX, y: c.midY), in: w)
        try await ctx.waitUntil("row c hovered (\(arm))", timeout: 2) { hoveredID() == t["c"] }
        await ctx.sleep(0.7)   // its tint, then ⋯, lock and ✓ after 0.3 s
        out["hovered"] = try await row(t["c"], "row-hovered-\(arm)")
        await E2EInput.hover(to: away, in: w)
        try await ctx.waitUntil("row c no longer hovered (\(arm))", timeout: 2) { hoveredID() == nil }

        // Loading: the selected row's pill is its progress (40 %).
        let (state, content, pending) = (pageA.liveState.loadState, pageA.liveState.mainContentLoadedAt, pageA.liveState.navigationPendingSince)
        pageA.liveState.loadState = .loading(0.4)
        pageA.liveState.mainContentLoadedAt = nil
        pageA.liveState.navigationPendingSince = nil
        await ctx.sleep(0.7)   // the fill's spring
        out["loading"] = try await row(t["a"], "row-loading-\(arm)")
        pageA.liveState.loadState = state
        pageA.liveState.mainContentLoadedAt = content
        pageA.liveState.navigationPendingSince = pending
        await ctx.sleep(0.5)
        return out
      }

      let old = try await draw(old: true)
      let new = try await draw(old: false)
      for state in ["plain", "selected", "hovered", "loading"] {
        let a = try ctx.unwrap(old[state], "old \(state)"), b = try ctx.unwrap(new[state], "new \(state)")
        guard ctx.expect(a.width == b.width && a.height == b.height, "the \(state) row is the same size with both buttons",
                         "\(a.width)×\(a.height) vs \(b.width)×\(b.height)") else { continue }
        var differ = 0
        for i in stride(from: 0, to: a.pixels.count, by: 4) {
          let delta = max(abs(Int(a.pixels[i]) - Int(b.pixels[i])), abs(Int(a.pixels[i + 1]) - Int(b.pixels[i + 1])),
                          abs(Int(a.pixels[i + 2]) - Int(b.pixels[i + 2])))
          if delta > 8 { differ += 1 }
        }
        let share = Double(differ) / Double(max(1, a.width * a.height))
        ctx.log(String(format: "row look %@: %d of %d pixels differ (%.3f %%)", state, differ, a.width * a.height, share * 100))
        ctx.metric("rowLook.\(state).differPercent", share * 100)
        ctx.expect(share < 0.01, "the \(state) row looks the same with the tap button (under 1 % of its pixels differ)",
                   String(format: "%.2f %%", share * 100))
      }
    }

    s.test("sidebar: a page row's tap button: a click shows the page, ⌘-click picks it, a double-click renames it",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.lockedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      ctx.log("pill button: \(TabRowView.pillPressTracking ? "ButtonStyle (DEW_ROW_LAYOUT_OLD)" : "tap")")
      let t = try await ctx.workspace(d, "Row clicks", tree: [("a", []), ("b", []), ("c", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      try await ctx.env.ensureForeground(w)
      @MainActor func point(_ id: String) async throws -> NSPoint {
        let f = try ctx.unwrap(await ctx.rowFrame(d, id), "row \(ctx.name(d, id))")
        return NSPoint(x: f.minX + min(70, f.width / 3), y: f.midY)
      }

      await d.e2eSelectTab(id: t["a"])
      try await ctx.waitUntil("a shown", timeout: 3) { workspace.primaryTab?.id.uuidString == t["a"] }
      let pb = try await point(t["b"])
      await E2EInput.click(at: pb, in: w)
      try await ctx.waitUntil("a click on b's row shows b", timeout: 3) { workspace.primaryTab?.id.uuidString == t["b"] }

      let pc = try await point(t["c"])
      await E2EInput.click(at: pc, in: w, modifiers: .command)
      try await ctx.waitUntil("⌘-click on c's row picks c", timeout: 3) { workspace.liveState.selection.contains { $0.id.uuidString == t["c"] } }
      ctx.expect(workspace.primaryTab?.id.uuidString == t["b"], "⌘-click doesn't show the page", workspace.primaryTab?.id.uuidString ?? "nil")
      app.actions.toggleSelection(try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == t["c"] }, "page c"))
      try await ctx.waitUntil("nothing picked", timeout: 2) { workspace.liveState.selection.isEmpty }
      await ctx.sleep(0.6)   // past a double-click's time

      let p = try await point(t["c"])
      await E2EInput.click(at: p, in: w, clickCount: 2)   // a click, then the second one (click count 2)
      try await ctx.waitUntil("a double-click on c's row renames it", timeout: 3) { app.sidebar.renamingTabID?.uuidString == t["c"] }
      ctx.expect(workspace.primaryTab?.id.uuidString == t["c"], "its first click showed c", workspace.primaryTab?.id.uuidString ?? "nil")
      app.sidebar.renamingTabID = nil
    }
  }
}
