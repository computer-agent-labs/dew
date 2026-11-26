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

    // VoiceOver and the UI tests find a toast by `content.toastStack`: today's stack hands that id to
    // each element in it (a container's id goes to the elements inside). The AppKit twin had it on a view that isn't an
    // element, so an assistive app found none while the toast showed (0 elements, 3 expected).
    // Foreground: the accessibility tree lists only windows on a shown desktop.
    s.test("toast: an assistive app finds the Mark as done toast by content.toastStack (its icon and title and Undo) and none once it goes",
           requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try await ctx.env.ensureForeground(w)
      let t = try await ctx.workspace(d, "Toast reader", tree: [("a", []), ("b", [])])
      let page = try ctx.unwrap(UUID(uuidString: t["a"]).flatMap(app.findTab), "page a")
      await d.e2eSelectTab(id: t["a"])
      app.toasts.clearAll()
      try await ctx.waitUntil("no toast has the id before", timeout: 3) { Self.axToastStack().isEmpty }
      app.actions.removeTab(page)
      // Held while it's read (it would go by itself 1.5 s after it came; reading the tree takes a while).
      try await ctx.waitUntil("the toast", timeout: 3) { app.toasts.toasts.contains { $0.title == BrowserActions.markedAsDoneTitle } }
      let held = app.toasts.toasts.filter { $0.title == BrowserActions.markedAsDoneTitle }.map(\.id)
      for id in held { app.toasts.update(id: id) { $0.sticky = true } }
      ctx.onCleanup { for id in held { app.toasts.dismiss(id: id) } }
      // All three in one read (a part-built tree doesn't count).
      try await ctx.waitUntil("an assistive app finds the toast", timeout: 2) {
        Self.axToastStack().map(\.role).sorted() == ["AXButton", "AXImage", "AXStaticText"]
      }
      let found = Self.axToastStack()
      ctx.log("content.toastStack: \(found.map { "\($0.role) \"\($0.text)\"" }.joined(separator: ", "))")
      ctx.expectEqual(found.map(\.role).sorted(), ["AXButton", "AXImage", "AXStaticText"], "its icon, title and Undo, nothing else")
      ctx.expect(found.contains { $0.role == "AXStaticText" && $0.text.contains("Marked as done") }, "the title is a text")
      ctx.expect(found.contains { $0.role == "AXButton" && $0.text.contains("Undo") }, "Undo is a button")
      // VoiceOver's press on Undo (AXPress) undoes, as a click does (the twin's pill had no press).
      let undo = try ctx.unwrap(Self.axToastUndo(), "the Undo element")
      ctx.expectEqual(AXUIElementPerformAction(undo, kAXPressAction as CFString), .success, "Undo takes AXPress")
      try await ctx.waitUntil("AXPress on Undo brings the page back", timeout: 3) {
        !page.liveState.pendingDeletion && (app.currentWorkspace?.tabs.contains(page) ?? false)
      }
      app.toasts.clearAll()
      // Today's keeps the three while the card slides out (a blank AXUnknown it leaves after is skipped by the read).
      try await ctx.waitUntil("none of its elements once it goes", timeout: 3) { Self.axToastStack().isEmpty }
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

  /// The toast's Undo button as an assistive app has it (id `content.toastStack`, role AXButton, its words with "Undo").
  @MainActor static func axToastUndo() -> AXUIElement? {
    func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
      var v: CFTypeRef?
      return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    func find(_ e: AXUIElement, _ depth: Int) -> AXUIElement? {
      guard depth < 80 else { return nil }
      let role = attr(e, kAXRoleAttribute) as? String ?? ""
      if role == "AXButton", attr(e, kAXIdentifierAttribute) as? String == "content.toastStack",
         [kAXTitleAttribute, kAXDescriptionAttribute].contains(where: { (attr(e, $0) as? String)?.contains("Undo") == true }) { return e }
      guard role != "AXWebArea" else { return nil }
      for child in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { if let hit = find(child, depth + 1) { return hit } }
      return nil
    }
    return find(AXUIElementCreateApplication(getpid()), 0)
  }

  /// The elements an assistive app reads in this app's windows (`AXUIElementCreateApplication`) whose id is
  /// `content.toastStack`: role and words (title, description, value). Pages' own trees are skipped.
  @MainActor static func axToastStack() -> [(role: String, text: String)] {
    func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
      var v: CFTypeRef?
      return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    var found: [(role: String, text: String)] = []
    func walk(_ e: AXUIElement, _ depth: Int) {
      guard depth < 80 else { return }
      let role = attr(e, kAXRoleAttribute) as? String ?? ""
      if attr(e, kAXIdentifierAttribute) as? String == "content.toastStack" {
        let words = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { attr(e, $0) as? String }.filter { !$0.isEmpty }
        // A blank AXUnknown with the id can stay ~4 s after a toast goes (a stale node, seen once): no element of
        // a toast, so every read skips it (before, during and after).
        if !(role == "AXUnknown" && words.isEmpty) { found.append((role, words.joined(separator: " | "))) }
      }
      guard role != "AXWebArea" else { return }
      for child in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { walk(child, depth + 1) }
    }
    walk(AXUIElementCreateApplication(getpid()), 0)
    return found
  }
}
