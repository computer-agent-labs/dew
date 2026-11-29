#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// ⌥[ / ⌥] walk the recently used pages across workspaces. The switch asks for a display refresh on the next turn;
/// that refresh once activated the page reached, re-stamping it as the newest, so the second ⌥[ went back to the page
/// the walk started on and ⌥] found nothing newer. Here through the app's own refreshes.
extension UISuites {
  func addLastAccessedTests(_ s: E2ESuite) {
    s.test("last-accessed pages: ⌥[ walks further back across workspaces, ⌥] comes forward again",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      let one = try await ctx.workspace(d, "Recent one", tree: [("a", []), ("b", [])])
      let two = try await ctx.workspace(d, "Recent two", tree: [("c", []), ("d", [])])
      // Used in the order a, c, b, d: the history alternates between the workspaces.
      for id in [one["a"], two["c"], one["b"], two["d"]] {
        await d.e2eSelectTab(id: id)
        try await ctx.waitUntil("page shown", timeout: 3) { d.e2eActiveTabID() == id }
      }
      @MainActor func step(_ id: CommandID, to expected: String, _ what: String) async throws {
        env.run(id)
        try await ctx.waitUntil(what, timeout: 3) { d.e2eActiveTabID() == expected }
        await ctx.sleep(0.3)   // the refreshes after the switch have run
        ctx.expectEqual(d.e2eActiveTabID(), expected, "\(what), and still there after the refreshes")
      }
      try await step(.previousLastAccessedPage, to: one["b"], "⌥[ to b")
      try await step(.previousLastAccessedPage, to: two["c"], "⌥[ again goes further back, to c")
      try await step(.previousLastAccessedPage, to: one["a"], "and again to a")
      try await step(.nextLastAccessedPage, to: two["c"], "⌥] forward to c")
      try await step(.nextLastAccessedPage, to: one["b"], "⌥] to b")
      try await step(.nextLastAccessedPage, to: two["d"], "⌥] back to d, where the walk started")
    }

    // ⌘T and Esc in the middle of a walk: the blank New Page isn't a page used, so ⌥] still goes forward.
    // Showing it settled the walk, and the pages walked back over were gone from the history. Runs the commands.
    s.test("last-accessed pages: a New Page given up during a walk leaves ⌥] going forward",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let one = try await ctx.workspace(d, "Walk one", tree: [("a", []), ("b", [])])
      let two = try await ctx.workspace(d, "Walk two", tree: [("c", []), ("d", [])])
      for id in [one["a"], two["c"], one["b"], two["d"]] {
        await d.e2eSelectTab(id: id)
        try await ctx.waitUntil("page shown", timeout: 3) { d.e2eActiveTabID() == id }
      }
      @MainActor func step(_ id: CommandID, to expected: String, _ what: String) async throws {
        env.run(id)
        try await ctx.waitUntil(what, timeout: 3) { d.e2eActiveTabID() == expected }
        await ctx.sleep(0.3)   // the refreshes after the switch have run
        ctx.expectEqual(d.e2eActiveTabID(), expected, "\(what), and still there after the refreshes")
      }
      try await step(.previousLastAccessedPage, to: one["b"], "⌥[ to b")
      try await step(.previousLastAccessedPage, to: two["c"], "⌥[ again, to c")
      env.run(.newPage, keyboardShortcut: true)   // ⌘T
      try await ctx.waitUntil("Lazy Search open on a New Page", timeout: 3) { c.e2eIsCommandBarOpen && d.e2eActiveTabID() != two["c"] }
      await ctx.sleep(0.3)
      env.modals.clickOut(keyboardShortcut: true)   // Esc
      try await ctx.waitUntil("back on c", timeout: 3) { !c.e2eIsCommandBarOpen && d.e2eActiveTabID() == two["c"] }
      await ctx.sleep(0.3)
      try await step(.nextLastAccessedPage, to: one["b"], "⌥] still goes forward, to b")
      try await step(.nextLastAccessedPage, to: two["d"], "and to d, where the walk started")
    }
  }
}
