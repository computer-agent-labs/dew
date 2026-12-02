#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Stills of the quick search's and Reopen closed page's keys in Classic and Modern, as Settings › Shortcuts and the cheat
/// sheet show them (each read live from the shortcut store): before and after a change of their keys.
extension UISuites {
  func addQuickSearchKeyLookTests(_ s: E2ESuite) {
    s.test("shortcuts: Classic's keys for Lazy Search and Reopen closed page, as Settings › Shortcuts and the cheat sheet show them (and Modern's)",
           timeout: 120, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let before = env.settings.settings
      let panel = app.rightPanel
      ctx.onCleanup {
        env.modals.dismiss()
        panel.showing = false
        env.settings.restore(before)
        env.shortcuts.rebuild()
      }
      let t = try await ctx.workspace(d, "Quick search key", tree: [("p", [])], urls: [try ctx.fixture("/tab", ["n": "83"])])
      try await ctx.clickRow(d, w, t["p"])
      _ = try await ctx.readyBrowser(d, w, t["p"])
      try await ctx.env.ensureForeground(w)
      // Classic's stills keep their first names; Modern's end in -modern.
      for mode in [ShortcutMappingMode.classic, .modern] {
        env.setMappingMode(mode)
        let suffix = mode == .classic ? "" : "-modern"
        ctx.log("\(mode): Lazy Search: \(env.shortcuts.shortcuts(for: .lazySearch).map(\.dewDescription)); Reopen closed page: \(env.shortcuts.shortcuts(for: .reopenClosedPage).map(\.dewDescription))")

        // Settings › Shortcuts, searched for each command.
        env.modals.present(.accountPreferences(.shortcuts))
        try await ctx.waitUntil("the search field", timeout: 5) { UIAnchors.frame("preferences.shortcuts.search", in: w) != nil }
        let field = try ctx.unwrap(UIAnchors.frame("preferences.shortcuts.search", in: w), "the search field")
        @MainActor func typed() -> String? { (w.firstResponder as? NSTextView)?.string }
        for (query, name) in [("lazy search", "quick-search-key-settings-lazy-search"), ("reopen", "quick-search-key-settings-reopen")] {
          await E2EInput.click(at: NSPoint(x: field.minX + 40, y: field.midY), in: w)
          try await ctx.waitUntil("the field has the keys", timeout: 2) { typed() != nil }
          await E2EInput.press("a", modifiers: .command, in: w)
          await E2EInput.type(query, in: w, interval: 0.08)
          try? await ctx.waitUntil("\"\(query)\" in the field", timeout: 3) { typed() == query }
          await ctx.sleep(0.6)
          // The matching rows into sight, past the Options group.
          if let list = UIAnchors.frame("preferences.shortcuts.list", in: w) {
            await E2EInput.smoothScroll(dy: -420, at: NSPoint(x: list.midX, y: list.midY), in: w, duration: 0.3)
            await ctx.sleep(0.5)
          }
          _ = ctx.capture(w, name + suffix)
        }
        env.modals.dismiss()
        await ctx.sleep(0.6)

        // The cheat sheet, at its top.
        w.makeFirstResponder(nil)
        env.run(.toggleCheatSheet)
        try await ctx.waitUntil("the cheat sheet opened", timeout: 3) { panel.showing && panel.sideViewType == .cheatSheet }
        await ctx.sleep(1.0)
        _ = ctx.capture(w, "quick-search-key-cheatsheet" + suffix)
        // Searched for Reopen closed page (set on the sheet's model, as a test may).
        let sheet = try ctx.unwrap(app.keptCheatSheet, "the cheat sheet")
        sheet.model.searchText = "reopen"
        await ctx.sleep(0.8)
        _ = ctx.capture(w, "quick-search-key-cheatsheet-reopen" + suffix)
        sheet.model.searchText = ""
        env.run(.toggleCheatSheet)
        try await ctx.waitUntil("the cheat sheet closed", timeout: 3) { !panel.showing }
        await ctx.sleep(0.6)
      }
    }
  }
}
