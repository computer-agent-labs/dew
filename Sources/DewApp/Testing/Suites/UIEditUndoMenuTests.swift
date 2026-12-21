#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import OSLog

/// Edit ▸ Undo is one item: Dew's last step ("Undo Mark as Done") where no field is typed in, a field's typing ("Undo
/// Typing") where one is, grayed out with neither. ⌘Z does the same, also under "Always the website" (Classic's
/// default), where the page's own undo would do nothing.
extension UISuites {
  func addEditUndoMenuTests(_ s: E2ESuite) {
    s.test("edit menu: Undo names Dew's last step, ⌘Z takes it back under Always the website, grayed with nothing, a field's typing",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let commands = try ctx.unwrap(app.commandSystem, "command system")
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let env = commands.env
      let mapping = env.shortcuts.mappingMode
      env.setMappingMode(.classic)
      ctx.onCleanup { env.setMappingMode(mapping) }
      ctx.expectEqual(env.settings.settings.shortcutPreference, .preferWebsite, "Classic's default: Always the website")

      let editMenu = try ctx.unwrap(NSApp.mainMenu?.items.first { $0.submenu?.title == "Edit" }?.submenu, "Edit menu")

      /// Opens the Edit menu over the window, captures the screen, and returns Undo's title and whether it's enabled. The
      /// menu tracks in a run loop of its own: a timer (which runs there) reads and captures it, then closes it.
      @MainActor func undoItem(_ capture: String) -> (title: String, enabled: Bool) {
        let shot = MenuShot()
        // Screen coordinates, below the window's top: the whole menu fits (the content view is flipped).
        let point = NSPoint(x: w.frame.midX, y: w.frame.maxY - 100)
        let read = Timer(timeInterval: 0.6, repeats: false) { _ in
          MainActor.assumeIsolated { shot.body?() }
        }
        let safety = Timer(timeInterval: 5, repeats: false) { _ in
          MainActor.assumeIsolated { shot.close?() }
        }
        shot.body = {
          let undo = editMenu.items.first
          shot.title = undo?.title ?? "?"
          shot.enabled = undo?.isEnabled ?? false
          shot.opened = E2EMenuWatch.hasMenuWindow()
          if let screen = w.screen { _ = ctx.captureScreen(screen, capture) }
          editMenu.cancelTracking()
        }
        shot.close = { editMenu.cancelTracking() }
        RunLoop.main.add(read, forMode: .common)
        RunLoop.main.add(safety, forMode: .common)
        _ = editMenu.popUp(positioning: nil, at: point, in: nil)
        read.invalidate()
        safety.invalidate()
        ctx.expect(shot.opened, "\(capture): the Edit menu showed on screen")
        ctx.log("\(capture): Undo is “\(shot.title)”, \(shot.enabled ? "enabled" : "grayed out")")
        return (shot.title, shot.enabled)
      }

      let page = try ctx.fixture("/tab", ["n": "61"])
      let t = try await ctx.workspace(d, "Edit undo", tree: [("1", []), ("2", []), ("3", [])], urls: Array(repeating: page, count: 3))
      let o = t.order
      try await ctx.clickRow(d, w, o[1])
      let b = try await ctx.readyBrowser(d, w, o[1])
      try await ctx.env.ensureForeground(w)
      let card = b.view.convert(b.view.bounds, to: nil)
      await E2EInput.click(at: NSPoint(x: card.midX, y: card.midY), in: w)
      try await ctx.waitUntil("the page has the keyboard", timeout: 3) { commands.resolver.snapshot(for: w).isWebContent }

      // 1. A page marked as done; the next page has the keyboard, no field.
      await E2EInput.press("w", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘W marks it done", timeout: 3) { ctx.tab(d, o[1]) == nil }
      try await ctx.waitUntil("the next page has the keyboard", timeout: 3) {
        w.firstResponder.map { String(describing: type(of: $0)) } == "RenderWidgetHostViewCocoa"
      }
      let dewStep = undoItem("edit-menu-undo-mark-as-done")
      ctx.expectEqual(dewStep.title, "Undo Mark as Done", "Undo names Dew's last step")
      ctx.expect(dewStep.enabled, "Undo is enabled")
      await E2EInput.press("z", modifiers: .command, in: w)
      let back = await ctx.poll(timeout: 3) { ctx.tab(d, o[1]) != nil }
      ctx.expect(back, "⌘Z brings the page back under Always the website")
      if !back { await d.e2eUndo() }
      ctx.expectEqual(ctx.order(d, t.ws), o, "back in place")

      // 2. Nothing to undo: grayed out.
      app.undoStack.removeAll { _ in true }
      try await ctx.waitUntil("a page has the keyboard", timeout: 3) { commands.resolver.snapshot(for: w).isWebContent }
      let nothing = undoItem("edit-menu-undo-nothing")
      ctx.expectEqual(nothing.title, "Undo", "plain Undo")
      ctx.expect(!nothing.enabled, "Undo is grayed out with nothing to undo")

      // 3. Typing in one of Dew's fields (the command bar): its own Undo Typing.
      env.run(.lazySearch)
      try await ctx.waitUntil("the command bar's field has the keyboard", timeout: 3) {
        c.e2eIsCommandBarOpen && w.firstResponder.map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
      }
      await E2EInput.type("hello", in: w)
      _ = await ctx.poll(timeout: 2) { c.e2eCommandBarText == "hello" }
      let typing = undoItem("edit-menu-undo-typing")
      ctx.expectEqual(typing.title, "Undo Typing", "a field's typing")
      ctx.expect(typing.enabled, "Undo Typing is enabled")
      // And it undoes it: ⌘Z (through Edit ▸ Undo, the window's undo manager) takes typing back. The bar's inline
      // completion edits the field too, so the step undone may leave a letter and its completion ("h" → "hulu.com").
      await E2EInput.press("z", modifiers: .command, in: w)
      let undone = await ctx.poll(timeout: 2) { c.e2eCommandBarText != "hello" }
      ctx.expect(undone, "⌘Z undoes the typing", "the field shows “\(c.e2eCommandBarText)”")
      ctx.expect(c.e2eIsCommandBarOpen, "the command bar stays open")
      env.modals.dismiss()
    }

    // A typing step in one of Dew's fields can name a range its text no longer has (the text set past the field's Undo).
    // Run, AppKit raised an out-of-range exception and Dew quit: Edit ▸ Undo catches it and clears the field's Undo, and
    // that press does nothing more. The next ⌘Z finds the field with nothing to undo and takes back Dew's last step, here
    // a pinned page's ✓. More presses go on walking Dew's steps.
    s.test("edit menu: ⌘Z on a field's typing step past its text clears the field's Undo, and the next brings back a pinned page marked done",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let commands = try ctx.unwrap(app.commandSystem, "command system")
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let env = commands.env
      try await ctx.env.ensureForeground(w)
      let page = try ctx.fixture("/tab", ["n": "62"])
      app.undoStack.removeAll { _ in true }
      let t = try await ctx.workspace(d, "Undo past a field", tree: [("P", []), ("a", [])], urls: [page, page])
      try await ctx.clickRow(d, w, t["P"])
      let b = try await ctx.readyBrowser(d, w, t["P"])
      let pinned = try ctx.unwrap(UUID(uuidString: t["P"]).flatMap(app.findTab), "the page")
      app.actions.togglePin(pinned, notify: false)
      try await ctx.waitUntil("the page is pinned", timeout: 3) { pinned.pinned }
      // The row settles in its pinned place, and the page has the keyboard.
      await ctx.sleep(0.4)
      let card = b.view.convert(b.view.bounds, to: nil)
      await E2EInput.click(at: NSPoint(x: card.midX, y: card.midY), in: w)
      await ctx.sleep(0.4)

      // ✓ on its row.
      let row = try ctx.unwrap(await ctx.rowFrame(d, t["P"]), "the page's row")
      await E2EInput.hover(to: NSPoint(x: row.midX, y: row.midY), in: w)
      var check: NSRect?
      try await ctx.waitUntil("✓ on the row", timeout: 3) { check = E2EViewFrames.frame("tabRow.done.\(t["P"])", in: w); return check != nil }
      let done = try ctx.unwrap(check, "✓")
      await E2EInput.click(at: NSPoint(x: done.midX, y: done.midY), in: w)
      try await ctx.waitUntil("the page is marked done", timeout: 3) { ctx.tab(d, t["P"]) == nil }

      // Lazy Search's field.
      env.run(.lazySearch)
      try await ctx.waitUntil("the command bar's field has the keyboard", timeout: 3) {
        c.e2eIsCommandBarOpen && w.firstResponder.map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
      }
      let editor = try ctx.unwrap(w.firstResponder as? NSTextView, "the field's editor")
      let undo = try ctx.unwrap(editor.undoManager, "the field's Undo")

      // Typing, then the field's text set past its Undo: the typing step now names words the field no longer has.
      await E2EInput.type("weekend plans", in: w)
      _ = await ctx.poll(timeout: 2) { editor.string.hasPrefix("weekend plans") }
      editor.breakUndoCoalescing()
      editor.string = "w"
      ctx.expect(undo.canUndo, "the field has typing to undo")
      let since = Date()

      await E2EInput.press("z", modifiers: .command, in: w)
      _ = await ctx.poll(timeout: 2) { undo.canUndo != true }
      await ctx.sleep(0.5)
      ctx.expect(undo.canUndo != true, "the field's Undo is cleared")
      ctx.expectEqual(editor.string, "w", "the field's text is untouched")
      ctx.expect(c.e2eIsCommandBarOpen, "the command bar stays open")
      ctx.expect(ctx.tab(d, t["P"]) == nil, "that press does nothing more: the pinned page stays done")
      let logged = (try? OSLogStore(scope: .currentProcessIdentifier))
        .flatMap { try? $0.getEntries(at: $0.position(date: since)) }?
        .compactMap { $0 as? OSLogEntryLog }
        .contains { $0.subsystem == "com.dewbrowser.macos" && $0.category == "undo" } ?? false
      ctx.expect(logged, "the catch left a line in Dew's log")

      await E2EInput.press("z", modifiers: .command, in: w)
      let back = await ctx.poll(timeout: 3) { ctx.tab(d, t["P"]) != nil }
      ctx.expect(back, "the next ⌘Z brings back the pinned page")

      for _ in 0..<3 {
        await E2EInput.press("z", modifiers: .command, in: w)
        await ctx.sleep(0.3)
      }
      ctx.expect(ctx.tab(d, t["P"]) != nil, "more presses leave the pinned page in place, and Dew running")
      env.modals.dismiss()
    }

    // A text view's typing goes from its window's Undo when the view leaves the window: the window's undo manager doesn't
    // keep the text a step changes alive, so a step left behind ran on freed memory at the next Undo there (Ask Dew's field
    // made anew after a workspace switch, a closed report) and Dew quit. Here the test keeps the view alive, so a step left
    // behind takes back its words instead.
    s.test("edit menu: a text view's typing leaves the window's Undo with it (Ask Dew's field and the report's text)") { ctx in
      let kinds: [(String, @MainActor () -> NSTextView)] = [("Ask Dew's field", { DewAgentFieldTextView() }),
                                                           ("the report's text", { ReportSheet.PictureTakingTextView() })]
      for (name, make) in kinds {
        let window = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: 300, height: 200), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        @MainActor func type(_ words: String, into view: NSTextView) async {
          view.allowsUndo = true
          window.contentView?.addSubview(view)
          window.makeFirstResponder(view)
          view.insertText(words, replacementRange: NSRange(location: NSNotFound, length: 0))
          view.breakUndoCoalescing()
          await ctx.sleep(0.05)
        }
        let stays = NSTextView(frame: NSRect(x: 0, y: 100, width: 300, height: 40))
        let leaves = make()
        leaves.frame = NSRect(x: 0, y: 0, width: 300, height: 40)
        await type("stays", into: stays)
        await type("leaves", into: leaves)
        leaves.removeFromSuperview()
        await ctx.sleep(0.05)
        let manager = try ctx.unwrap(window.undoManager, "\(name): the window's undo manager")
        ctx.expect(manager.canUndo, "\(name): the typing still in the window can be undone")
        manager.undo()
        ctx.expectEqual(stays.string, "", "\(name): Undo takes back the typing still in the window")
        ctx.expectEqual(leaves.string, "leaves", "\(name): the words of the view that left are untouched")
        ctx.expect(!manager.canUndo, "\(name): nothing of the view that left is left to undo")
        window.close()
      }
    }
  }
}

/// What the Edit menu showed while it tracked (`addEditUndoMenuTests`): filled in by a timer in the menu's run loop.
@MainActor
private final class MenuShot: @unchecked Sendable {
  var title = "?"
  var enabled = false
  var opened = false
  var body: (@MainActor () -> Void)?
  var close: (@MainActor () -> Void)?
}
