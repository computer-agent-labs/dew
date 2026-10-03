import AppKit
import DewCore

/// Found: hovering a page row's favicon, title or buttons didn't count as hovering the row (no tint, no ⋯ /
/// lock / ✓, no select box) — the hover zones sat on a layer behind the row's content. Only the row's padding worked.
///
/// The pointer is moved with `E2EInput.hover` (real cursor + posted move): the rows live in NSTableView cells, each its
/// own NSHostingView, and AppKit re-checks those tracking areas against the hardware cursor — a posted move alone got
/// "entered" at the row and "exited" at the real cursor's position right after, so the row never stayed hovered.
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
      @MainActor func control(_ name: String) -> NSRect? { E2EViewFrames.frame("tabRow.\(name).\(id)", in: w) }
      let content = try ctx.unwrap(w.contentView, "content view")
      let away = NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY)   // over the page, off the sidebar
      for (label, x) in [("title", f.midX), ("favicon", f.minX + 22)] {
        await E2EInput.hover(to: away, in: w)
        try await ctx.waitUntil("no row hovered before the \(label)", timeout: 2) { hoveredID() == nil }
        await E2EInput.hover(to: NSPoint(x: x, y: f.midY), in: w)
        try await ctx.waitUntil("pointer on the row's \(label) hovers the row", timeout: 2) { hoveredID() == id }
        await ctx.sleep(0.4)   // ⋯ / lock appear after 0.3 s
        ctx.expect(hoveredID() == id, "the row stays hovered on its \(label)")
      }
      // The favicon is in the left third: the select zone (the favicon turns into the grip).
      try await ctx.waitUntil("the favicon (left third) shows the grip", timeout: 2) { control("grip") != nil }
      // The long-hover buttons show and hovering them keeps the row hovered.
      try await ctx.waitUntil("⋯, lock and ✓ show on a hovered row", timeout: 2) {
        control("options") != nil && control("lock") != nil && control("done") != nil
      }
      ctx.capture(w, "row-hovered")
      for name in ["options", "lock", "done"] {
        let b = try ctx.unwrap(control(name), "\(name) button")
        await E2EInput.hover(to: NSPoint(x: b.midX, y: b.midY), in: w)
        await ctx.sleep(0.25)
        ctx.expect(hoveredID() == id, "pointer on the row's \(name) button keeps the row hovered", hoveredID() ?? "nil")
        ctx.expect(control(name) != nil, "the \(name) button stays while hovered")
      }
      await E2EInput.hover(to: away, in: w)
      try await ctx.waitUntil("leaving the row ends the hover", timeout: 2) { hoveredID() == nil }
      try await ctx.waitUntil("⋯ and ✓ go away with the hover", timeout: 2) { control("options") == nil && control("done") == nil }
    }

    // Found: a rename opened with the page title already filled in (and selected). A rename starts from the page's
    // custom title — empty when it has none, the title showing as the placeholder. The context-menu path never reset
    // the field, and recycled table cells kept the previous page's text.
    s.test("sidebar: renaming a page without a custom title starts empty, its title as the placeholder",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Rename", tree: [("a", []), ("b", [])])
      let b = try ctx.unwrap(UUID(uuidString: ids["b"]), "row b")
      @MainActor func renameField(in view: NSView) -> SidebarNSTextField? {
        if let field = view as? SidebarNSTextField { return field }
        for sub in view.subviews { if let found = renameField(in: sub) { return found } }
        return nil
      }
      app.sidebar.renamingTabID = b   // the context menu's "Rename"
      defer { app.sidebar.renamingTabID = nil }
      try await ctx.waitUntil("rename field shown", timeout: 3) { w.contentView.flatMap(renameField) != nil }
      let field = try ctx.unwrap(w.contentView.flatMap(renameField), "rename field")
      ctx.expectEqual(field.stringValue, "", "no text filled in")
      // The page's title, else its URL (a page whose title is still empty — loading, no <title> — showed an empty one).
      let tab = try ctx.unwrap(app.library.tab(withID: b), "page b")
      ctx.expect(!(field.placeholderString ?? "").isEmpty, "the page title shows as the placeholder", field.placeholderString ?? "nil")
      try await ctx.waitUntil("the placeholder is the page's title, else its URL", timeout: 2) {
        field.placeholderString == tab.renamePlaceholder
      }
      try await ctx.waitUntil("rename owns the active editor", timeout: 3) {
        field.currentEditor() != nil && w.firstResponder === field.currentEditor()
      }
      let editor = try ctx.unwrap(field.currentEditor() as? NSTextView, "rename editor")
      ctx.expect(!field.drawsBackground && field.backgroundColor?.alphaComponent == 0,
                 "the rename field blends into the row")
      ctx.expect(!editor.drawsBackground && editor.backgroundColor.alphaComponent == 0,
                 "the active editor has no opaque rectangle")
      await E2EInput.type("Blended rename", in: w)
      try await ctx.waitUntil("typing reaches the rename field", timeout: 2) { field.stringValue == "Blended rename" }
      ctx.capture(w, "rename-blended-typing")
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("Return saves the rename", timeout: 2) {
        tab.overriddenTitle == "Blended rename" && app.sidebar.renamingTabID == nil
      }
      app.sidebar.renamingTabID = b
      try await ctx.waitUntil("rename reopens with an editor", timeout: 3) {
        w.contentView.flatMap(renameField)?.currentEditor() != nil
      }
      await E2EInput.type("Do not save", in: w)
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Escape closes rename", timeout: 2) { app.sidebar.renamingTabID == nil }
      ctx.expectEqual(tab.overriddenTitle, "Blended rename", "Escape keeps the saved title")
    }
  }
}
