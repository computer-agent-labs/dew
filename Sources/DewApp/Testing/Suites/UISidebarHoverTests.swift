import AppKit
import DewCore

/// Found: hovering a page row's favicon, title or buttons didn't count as hovering the row (no tint, no ⋯ /
/// lock / ✓, no select box) — the hover zones sat on a layer behind the row's content. Only the row's padding worked.
extension UISuites {
  func addSidebarHoverTests(_ s: E2ESuite) {
    s.test("sidebar: hovering a row's favicon or title counts as hovering the row", requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Hover", tree: [("a", []), ("b", [])])
      let id = try ctx.unwrap(ids["b"], "row b")
      try await ctx.env.ensureForeground(w)
      let f = try ctx.unwrap(await ctx.rowFrame(d, id), "row frame")
      @MainActor func hoveredID() -> String? { app.currentWorkspace?.liveState.hoveringTab?.id.uuidString }
      let content = try ctx.unwrap(w.contentView, "content view")
      let away = NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY)   // over the page, off the sidebar
      for (label, x) in [("title", f.midX), ("favicon", f.minX + 22)] {
        await E2EInput.move(to: away, in: w)
        try await ctx.waitUntil("no row hovered before the \(label)", timeout: 2) { hoveredID() == nil }
        await E2EInput.move(to: NSPoint(x: x, y: f.midY), in: w)
        try await ctx.waitUntil("pointer on the row's \(label) hovers the row", timeout: 2) { hoveredID() == id }
      }
      await E2EInput.move(to: away, in: w)
      try await ctx.waitUntil("leaving the row ends the hover", timeout: 2) { hoveredID() == nil }
    }
  }
}
