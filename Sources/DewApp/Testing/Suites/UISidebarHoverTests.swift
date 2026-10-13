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

    s.test("sidebar: lock button toggles from every edge of its rectangle", requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let ids = try await ctx.workspace(d, "Lock hit area", tree: [("a", []), ("b", [])])
      let id = try ctx.unwrap(ids["b"], "row b")
      let activeID = d.e2eActiveTabID()
      try await ctx.env.ensureForeground(w)
      @MainActor func buttonFrame() -> NSRect? { E2EViewFrames.frame("tabRow.lock.\(id)", in: w) }
      for (edge, x, y) in [("left", 0.05, 0.5), ("right", 0.95, 0.5), ("top", 0.5, 0.95), ("bottom", 0.5, 0.05)] {
        // Locking moves the row and removes its Done button; reacquire its geometry for each click.
        for locked in [true, false] {
          let row = try ctx.unwrap(await ctx.rowFrame(d, id), "row frame")
          await E2EInput.hover(to: NSPoint(x: row.midX, y: row.midY), in: w)
          try await ctx.waitUntil("lock button visible", timeout: 2) { buttonFrame() != nil }
          await ctx.sleep(0.4)   // wait for the hover / row movement animations
          let frame = try ctx.unwrap(buttonFrame(), "lock button frame")
          let point = NSPoint(x: frame.minX + frame.width * x, y: frame.minY + frame.height * y)
          await E2EInput.hover(to: point, in: w)
          await ctx.sleep(0.35)   // the icon's hover flip must not shrink the target
          await E2EInput.click(at: point, in: w)
          try await ctx.waitUntil("\(edge) edge sets locked=\(locked)", timeout: 2) { ctx.tab(d, id)?.isLocked == locked }
          ctx.expectEqual(d.e2eActiveTabID(), activeID, "the lock click does not select the page row")
        }
      }
      ctx.capture(w, "lock-button-edges")
      ctx.checkTree(d, "after toggling the lock at every edge")
    }

    // Found: with Auto-order locked pages on, unlocking a subpage whose siblings were all locked sent it to the
    // end of the list, where it showed as a subpage of the last page. It stays under its parent, below its siblings.
    s.test("sidebar: auto-order keeps an unlocked subpage under its parent", requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let wasOrdered = app.preferences.orderedLockedTabList
      ctx.onCleanup { app.setBoolPreference(.orderedLockedTabList, wasOrdered) }
      app.setBoolPreference(.orderedLockedTabList, true)
      let t = try await ctx.workspace(d, "Unlock subpage", tree: [("A", ["a1", "a2"]), ("B", []), ("C", [])])
      for name in ["A", "a1", "a2"] {
        let tab = try ctx.unwrap(UUID(uuidString: t[name]).flatMap(app.findTab), "tab \(name)")
        app.actions.toggleLock(tab, notify: false)
      }
      let family = [t["A"], t["a1"], t["a2"]]
      let others = ctx.order(d, t.ws).filter { !family.contains($0) }
      ctx.expectEqual(ctx.order(d, t.ws), family + others, "locked A, a1, a2 come first")
      let id = t["a1"]
      try await ctx.env.ensureForeground(w)
      @MainActor func buttonFrame() -> NSRect? { E2EViewFrames.frame("tabRow.lock.\(id)", in: w) }
      let row = try ctx.unwrap(await ctx.rowFrame(d, id), "a1 row frame")
      await E2EInput.hover(to: NSPoint(x: row.midX, y: row.midY), in: w)
      try await ctx.waitUntil("a1's lock button visible", timeout: 2) { buttonFrame() != nil }
      await ctx.sleep(0.4)   // wait for the hover animations
      let frame = try ctx.unwrap(buttonFrame(), "a1's lock button frame")
      await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w)
      try await ctx.waitUntil("a1 unlocked", timeout: 2) { ctx.tab(d, id)?.isLocked == false }
      ctx.expectEqual(ctx.order(d, t.ws), [t["A"], t["a2"], t["a1"]] + others, "a1 moved below a2, not to the end")
      ctx.expectEqual(ctx.tab(d, id)?.parentID, t["A"], "a1 is still A's subpage")
      await ctx.sleep(0.4)   // let the row move settle before reading the rendered rows
      ctx.capture(w, "unlocked-subpage")
      ctx.checkTree(d, "after unlocking the subpage")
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
