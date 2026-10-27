import AppKit
import DewCore

/// A click in the middle of a toast's "Undo ⌘Z" pill once did nothing (4 of 4 launches):
/// the plain button only took clicks on what it draws, and its middle is the gap between the title and the key caps.
extension UISuites {
  func addToastUndoTests(_ s: E2ESuite) {
    s.test("toast: a click anywhere on Undo, its middle too, brings the page marked done back",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try await ctx.env.ensureForeground(w)
      let t = try await ctx.workspace(d, "Toast undo", tree: [("a", []), ("b", []), ("c", [])])
      for name in ["a", "b"] {
        let page = try ctx.unwrap(UUID(uuidString: t[name]).flatMap(app.findTab), "page \(name)")
        await d.e2eSelectTab(id: t[name])
        app.actions.removeTab(page)
        try await ctx.waitUntil("\(name): the Undo toast shows", timeout: 3) {
          E2EViewFrames.frame("toast.action", in: w) != nil && app.toasts.visibleToasts.contains { $0.action != nil }
        }
        let hint = app.toasts.visibleToasts.first { $0.action?.title == "Undo" }?.action?.shortcutHint ?? []
        let expected = app.commandSystem?.env.shortcuts.displayShortcut(for: .undoLastAction)?.strings ?? []
        ctx.expectEqual(hint, expected, "\(name): the toast shows undo's own key")
        var pill = try ctx.unwrap(E2EViewFrames.frame("toast.action", in: w), "the Undo pill")
        // Hovering the stack fans it out: the pill's frame after that is the one clicked.
        await E2EInput.hover(to: NSPoint(x: pill.midX, y: pill.midY), in: w)
        await ctx.sleep(0.4)
        pill = E2EViewFrames.frame("toast.action", in: w) ?? pill
        ctx.capture(w, "toast-undo-\(name)")
        await E2EInput.click(at: NSPoint(x: pill.midX, y: pill.midY), in: w)
        try await ctx.waitUntil("\(name): the click on the pill's middle brings the page back", timeout: 3) {
          !page.liveState.pendingDeletion && (app.currentWorkspace?.tabs.contains(page) ?? false)
        }
        await ctx.sleep(0.5)
      }
    }
  }
}
