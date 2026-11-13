import AppKit
import DewCore

/// UI anchors (`UIAnchors`): the controls Help's guides point at are
/// tagged where the person sees them, in a real window, and every setting's row carries `settings.<key>`.
extension UISuites {
  func addAnchorsTests(_ s: E2ESuite) {
    s.test("anchors: the guides' controls are on screen where they're tagged: New workspace, the page's row, Lazy Search's field, the Profile row, Settings rows and Shortcuts",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      ctx.expect(UIAnchors.enabled, "anchors are on")
      let t = try await ctx.workspace(d, "Anchors", tree: [("a", [])])
      let page = try ctx.unwrap(t["a"], "page a")
      await d.e2eSelectTab(id: page)

      @MainActor func onScreen(_ id: String, _ what: String) async throws {
        try await ctx.waitUntil(what, timeout: 5) { UIAnchors.frame(id, in: w) != nil }
        if let frame = UIAnchors.frame(id, in: w), let content = w.contentView {
          ctx.expect(content.bounds.intersects(frame), "\(what) is inside the window")
        }
        ctx.expect(UIAnchors.describe(id) != nil, "\(id) is described for guides")
      }

      // The sidebar and the top bar.
      try await onScreen("sidebar.newWorkspace", "New workspace")
      try await onScreen("tabRow.row.\(page)", "the page's row")
      try await onScreen("sidebar.workspaceTitle", "the workspace's name")
      try await onScreen("topbar.lazySearch", "Lazy Search's button")
      try await onScreen("topbar.splitScreen", "Side page's button")

      // Lazy Search's field.
      env.modals.present(.lazySearch(LazySearchRequest()))
      try await onScreen("commandBar.field", "Lazy Search's field")
      env.modals.dismiss()
      try await ctx.waitUntil("Lazy Search closed", timeout: 3) { UIAnchors.frame("commandBar.field", in: w) == nil }

      // The workspace's settings: its Profile row.
      let workspace = try ctx.unwrap(app.currentWorkspace, "the workspace")
      workspace.liveState.editingAttribute = .settings
      ctx.onCleanup { workspace.liveState.editingAttribute = nil }
      // A popover: its own window, beside the browser window.
      try await ctx.waitUntil("the workspace's Profile row, in the settings popover", timeout: 5) {
        NSApp.windows.contains { $0 !== w && $0.isVisible && UIAnchors.frame("workspaceSettings.profile", in: $0) != nil }
      }
      ctx.expect(UIAnchors.describe("workspaceSettings.profile") != nil, "the Profile row is described for guides")
      workspace.liveState.editingAttribute = nil

      // Settings › General and › Shortcuts: rows tagged by setting key.
      defer { env.modals.dismiss() }
      env.modals.present(.accountPreferences(.general))
      for key in ["downloads-folder", "quit-protection", "reduce-hints", "page-previews"] {   // Basics, at the top
        try await onScreen("settings.\(key)", "the \(key) row")
      }
      ctx.capture(w, "anchors-settings-general")
      env.modals.present(.accountPreferences(.shortcuts))
      try await onScreen("settings.shortcut-mapping", "Shortcut style")
      try await onScreen("preferences.shortcuts.search", "Search shortcuts")
      // The list is lazy: only the rows in sight are built, each tagged with its command.
      try await ctx.waitUntil("commands' rows in Shortcuts", timeout: 5) {
        !UIAnchors.ids(prefix: "preferences.shortcuts.row.", in: w).isEmpty
      }
      for id in UIAnchors.ids(prefix: "preferences.shortcuts.row.", in: w).prefix(3) {
        ctx.expect(UIAnchors.describe(id) != nil, "\(id) is described for guides")
      }
    }
  }
}
