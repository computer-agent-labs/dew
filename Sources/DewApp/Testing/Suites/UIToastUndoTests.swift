import AppKit
import DewCore

/// Found: a click in the middle of a toast's "Undo ⌘Z" pill did nothing (4 of 4 launches):
/// the plain button only took clicks on what it draws, and its middle is the gap between the title and the key caps.
extension UISuites {
  func addToastUndoTests(_ s: E2ESuite) {
    s.test("toast: a click anywhere on Undo, its middle too, brings the page marked done back",
           requires: [.shellDriver, .fixtures]) { ctx in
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

    // ⇧⌘T's command (Traditional): the page marked as done last comes back though another page was moved since, and
    // the move stays for Undo to take back. Runs the commands, so it needs no key window.
    s.test("undo: Reopen closed page brings back the page marked done, and leaves what was done since",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let t = try await ctx.workspace(d, "Reopen", tree: [("a", []), ("b", []), ("c", [])])
      // The undo stack is the app's: earlier tests, and this workspace's own setup (its seed page is marked as done),
      // leave closed pages on it, which the second Reopen closed page below would bring back.
      app.undoStack.removeAll { _ in true }
      let a = try ctx.unwrap(UUID(uuidString: t["a"]).flatMap(app.findTab), "page a")
      let b = try ctx.unwrap(UUID(uuidString: t["b"]).flatMap(app.findTab), "page b")
      await d.e2eSelectTab(id: t["c"])
      let home = try ctx.unwrap(app.currentWorkspace, "the workspace")
      let quick = app.actions.ensureQuick()
      app.actions.removeTab(a)
      // In place: the window stays on this workspace.
      app.actions.moveTab(b, to: quick, inPlace: true)
      try ctx.require(a.liveState.pendingDeletion && b.workspace === quick, "a is marked as done, then b moved to Quick")
      env.run(.reopenClosedPage, keyboardShortcut: true)
      try await ctx.waitUntil("a is back", timeout: 3) {
        !a.liveState.pendingDeletion && (app.currentWorkspace?.tabs.contains(a) ?? false)
      }
      ctx.expect(b.workspace === quick, "the move made since stays", "b came back")
      env.run(.reopenClosedPage, keyboardShortcut: true)
      ctx.expect(b.workspace === quick, "with no closed page left, it does nothing", "b came back")
      ctx.expectEqual(app.undoStack.actions.map(\.title), ["Page moved"], "the move is all that is left to undo")
      env.run(.undoLastAction, keyboardShortcut: true)
      try await ctx.waitUntil("Undo takes the move back", timeout: 3) { b.workspace === home }
    }
  }
}
