import AppKit
import DewCore

/// Sidebar footer (request 2026-09-29): the workspace title section, then
/// sync and ⌘; no gift or help buttons. ⌘ opens the Command Line on the
/// cheat sheet and feedback; sync's text is its tooltip (above the button). A click on the title opens Workspace
/// Settings, where the name and icon are edited.
extension UISuites {
  func addSidebarFooterTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .foreground, .fixtures]

    s.test("sidebar footer: title, sync, ⌘ in one row at the bottom; sync's tooltip above it; ⌘ opens the Command Line on the cheat sheet and feedback",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      _ = try await ctx.workspace(d, "Footer", tree: [("a", [])])
      try await ctx.env.ensureForeground(w)
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame("sidebarFooter.\(id)", in: w) }
      try await ctx.waitUntil("the footer is on screen", timeout: 3) { frame("workspace") != nil && frame("sync") != nil && frame("commandLine") != nil }
      let title = try ctx.unwrap(frame("workspace"), "title"), sync = try ctx.unwrap(frame("sync"), "sync")
      let command = try ctx.unwrap(frame("commandLine"), "⌘")
      ctx.log("title \(title) sync \(sync) ⌘ \(command)")
      ctx.expect(title.maxX <= sync.minX && sync.maxX <= command.minX, "title, then sync, then ⌘ from left to right")
      ctx.expect(abs(title.midY - sync.midY) < 4 && abs(sync.midY - command.midY) < 4, "one row")
      ctx.expect(title.minY < 50, "at the bottom of the window", "title minY \(Int(title.minY))")

      // Tooltip: an NSPopover window above the button (its frame includes shadow margins, so compare centres).
      await E2EInput.hover(to: NSPoint(x: sync.midX, y: sync.midY), in: w)
      let syncOnScreen = w.convertToScreen(sync)
      @MainActor func tooltipAbove() -> NSWindow? {
        NSApp.windows.first { $0 !== w && $0.isVisible && String(describing: type(of: $0)).contains("Popover") && $0.frame.midY > syncOnScreen.maxY }
      }
      try await ctx.waitUntil("sync's tooltip shows above it", timeout: 3) { tooltipAbove() != nil }
      _ = ctx.capture(w, "footer-sync-tooltip")

      await E2EInput.hover(to: NSPoint(x: command.midX, y: command.midY), in: w)
      await E2EInput.click(at: NSPoint(x: command.midX, y: command.midY), in: w)
      try await ctx.waitUntil("the Command Line opens", timeout: 3) { c.e2eIsCommandBarOpen && !c.e2eCommandBarResults().isEmpty }
      ctx.onCleanup { E2ECommandDriver.system?.env.modals.dismiss() }
      let first = c.e2eCommandBarResults().prefix(2).map(\.title)
      ctx.expectEqual(first, ["Shortcuts cheat sheet", "Send feedback"], "the Command Line opens on the cheat sheet and feedback")
      _ = ctx.capture(w, "footer-command-line")
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("the Command Line closes", timeout: 3) { !c.e2eIsCommandBarOpen }
    }

    s.test("sidebar footer: the title opens Workspace Settings; the name and icon are edited there (Return saves, Esc reverts, ⌥W focuses the name)",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Title", tree: [("a", [])])
      let ws = try ctx.unwrap(UUID(uuidString: tree.ws).flatMap { app.library.workspace(withID: $0) }, "workspace")
      ctx.onCleanup { ws.liveState.editingAttribute = nil }
      try await ctx.env.ensureForeground(w)
      let original = ws.title ?? ""
      @MainActor func popover() -> NSWindow? {
        NSApp.windows.first { $0 !== w && $0.isVisible && E2EViewFrames.frame("workspaceSettings.name", in: $0) != nil }
      }
      @MainActor func center(_ r: NSRect) -> NSPoint { NSPoint(x: r.midX, y: r.midY) }
      @MainActor func typingInPopover() -> Bool {
        guard let p = popover(), p.isKeyWindow, let editor = p.firstResponder as? NSTextView else { return false }
        return editor.isFieldEditor
      }

      let title = try ctx.unwrap(E2EViewFrames.frame("sidebarFooter.workspace", in: w), "footer title")
      await E2EInput.hover(to: center(title), in: w)
      await E2EInput.click(at: center(title), in: w)
      try await ctx.waitUntil("Workspace Settings opens", timeout: 3) { ws.liveState.editingAttribute == .settings && popover() != nil }
      let p = try ctx.unwrap(popover(), "popover")
      ctx.expect(E2EViewFrames.frame("workspaceSettings.icon", in: p) != nil, "the icon is in the popover")
      // Above the footer, arrow down (beside it, AppKit pushed it up and the arrow slid into its corner).
      ctx.expect(p.frame.midY > w.convertToScreen(title).maxY, "the popover opens above the title",
                 "popover \(p.frame), title \(w.convertToScreen(title))")

      // Name: click the field, type, Return saves and closes.
      let name = try ctx.unwrap(E2EViewFrames.frame("workspaceSettings.name", in: p), "name field")
      await E2EInput.click(at: NSPoint(x: name.minX + 30, y: name.midY), in: p)
      try await ctx.waitUntil("typing goes to the name field", timeout: 2) { typingInPopover() }
      await E2EInput.press("a", modifiers: .command, in: p)
      let renamed = "Footer \(Int.random(in: 100...999))"
      await E2EInput.type(renamed, in: p)
      await E2EInput.press(.returnKey, in: p)
      try await ctx.waitUntil("Return renamed the workspace and closed the popover", timeout: 3) {
        ws.title == renamed && ws.liveState.editingAttribute == nil && popover() == nil
      }
      ctx.expect(ws.title != original, "renamed")

      // ⌥W opens the popover with the name focused; Esc reverts and closes.
      await E2EInput.press("w", modifiers: .option, in: w)
      try await ctx.waitUntil("⌥W opens the popover on the name", timeout: 3) { ws.liveState.editingAttribute == .title && typingInPopover() }
      let p2 = try ctx.unwrap(popover(), "popover")
      await E2EInput.type("zzz", in: p2)
      await E2EInput.press(.escape, in: p2)
      try await ctx.waitUntil("Esc closed the popover", timeout: 3) { ws.liveState.editingAttribute == nil && popover() == nil }
      ctx.expectEqual(ws.title, renamed, "Esc kept the saved name")

      // Icon: the icon button shows the picker in the popover; a pick applies at once.
      await E2EInput.click(at: center(title), in: w)
      try await ctx.waitUntil("Workspace Settings opens again", timeout: 3) { popover() != nil }
      let p3 = try ctx.unwrap(popover(), "popover")
      let settingsSize = p3.frame.size
      let icon = try ctx.unwrap(E2EViewFrames.frame("workspaceSettings.icon", in: p3), "icon button")
      await E2EInput.click(at: center(icon), in: p3)
      try await ctx.waitUntil("the icon picker shows", timeout: 3) {
        ws.liveState.editingAttribute == .icon && E2EViewFrames.frame("workspaceSettings.iconPicker", in: p3) != nil
      }
      await ctx.sleep(0.4)
      ctx.expect(abs(p3.frame.width - settingsSize.width) < 1 && abs(p3.frame.height - settingsSize.height) < 1,
                 "the picker takes the settings section's place (the popover keeps its size)", "\(settingsSize) → \(p3.frame.size)")
      let cell = try ctx.unwrap(E2EViewFrames.frame("workspaceSettings.iconCell.🚀", in: p3), "🚀 cell")
      await E2EInput.click(at: center(cell), in: p3)
      try await ctx.waitUntil("the pick applied", timeout: 3) { ws.icon == "🚀" }
      _ = ctx.capture(w, "footer-settings-icon")

      // A click on the title closes the popover (it doesn't reopen).
      await E2EInput.click(at: center(title), in: w)
      await ctx.sleep(0.5)
      ctx.expect(popover() == nil && ws.liveState.editingAttribute == nil, "a click on the title closes the popover")
    }
  }
}
