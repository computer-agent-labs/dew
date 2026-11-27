#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Edit ▸ Undo is one item: Dew's last step ("Undo Mark as Done") where no field is typed in, a field's typing ("Undo
/// Typing") where one is, greyed out with neither. ⌘Z does the same, also under "Always the website" (Traditional's
/// default), where the page's own undo would do nothing.
extension UISuites {
  func addEditUndoMenuTests(_ s: E2ESuite) {
    s.test("edit menu: Undo names Dew's last step, ⌘Z takes it back under Always the website, greyed with nothing, a field's typing",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let commands = try ctx.unwrap(app.commandSystem, "command system")
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let env = commands.env
      let mapping = env.shortcuts.mappingMode
      env.setMappingMode(.traditional)
      ctx.onCleanup { env.setMappingMode(mapping) }
      ctx.expectEqual(env.settings.settings.shortcutPreference, .preferWebsite, "Traditional's default: Always the website")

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
        ctx.log("\(capture): Undo is “\(shot.title)”, \(shot.enabled ? "enabled" : "greyed out")")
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

      // 2. Nothing to undo: greyed out.
      app.undoStack.removeAll { _ in true }
      try await ctx.waitUntil("a page has the keyboard", timeout: 3) { commands.resolver.snapshot(for: w).isWebContent }
      let nothing = undoItem("edit-menu-undo-nothing")
      ctx.expectEqual(nothing.title, "Undo", "plain Undo")
      ctx.expect(!nothing.enabled, "Undo is greyed out with nothing to undo")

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
