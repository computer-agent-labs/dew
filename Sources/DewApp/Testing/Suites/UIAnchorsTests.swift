#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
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
      // A page that isn't there has no row.
      ctx.expect(UIAnchors.frame("tabRow.row.\(UUID().uuidString)", in: w) == nil, "no frame for a page that isn't there")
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

      // Every setting whose row always shows is in the section its description names (`UIAnchors.settingPlaces`).
      defer { env.modals.dismiss() }
      let places = UIAnchors.settingPlaces.filter { $0.value.category != nil && $0.value.shownWhen == nil }
      let sections = Dictionary(grouping: places, by: { $0.value.category! })
      for (category, rows) in sections.sorted(by: { $0.key.name < $1.key.name }) {
        env.modals.dismiss()
        try await ctx.waitUntil("Settings closed", timeout: 3) { env.modals.modal == nil }
        env.modals.present(.accountPreferences(category))
        try await ctx.waitUntil("Settings › \(category.name)", timeout: 5) {
          if case .accountPreferences(let shown)? = env.modals.modal { return shown == category } else { return false }
        }
        // The page's own list, to scroll a row below the fold into sight (Shortcuts' rows are at its top).
        let list: String? = switch category {
        case .general: "preferences.general.list"
        case .pagesAndLinks: "preferences.pagesAndLinks.list"
        case .websiteSettings: "preferences.websites.list"
        case .advanced: "preferences.advanced.list"
        case .dewAgent: "preferences.dewAgent.list"
        default: nil
        }
        for (key, place) in rows.sorted(by: { $0.key < $1.key }) {
          _ = try await ctx.visibleControl("settings.\(key)", in: w, "\(place.label) in Settings › \(category.name)", scrollingIn: list)
        }
        ctx.capture(w, "anchors-settings-\(category.name.lowercased().replacingOccurrences(of: " & ", with: "-"))")
      }
      ctx.log("not checked here (rows that show only sometimes): \(UIAnchors.settingPlaces.filter { $0.value.shownWhen != nil }.keys.sorted())")
      env.modals.dismiss()
      try await ctx.waitUntil("Settings closed", timeout: 3) { env.modals.modal == nil }
      env.modals.present(.accountPreferences(.shortcuts))
      try await onScreen("preferences.shortcuts.search", "Search shortcuts")
      // The list is lazy: only the rows in sight are built, each tagged with its command.
      try await ctx.waitUntil("commands' rows in Shortcuts", timeout: 5) {
        !UIAnchors.ids(prefix: "preferences.shortcuts.row.", in: w).isEmpty
      }
      for id in UIAnchors.ids(prefix: "preferences.shortcuts.row.", in: w).prefix(3) {
        ctx.expect(UIAnchors.describe(id) != nil, "\(id) is described for guides")
      }
    }

    s.test("anchors: a page's row found through the sidebar is that row: with the pointer on it, its ⋯ or Done is inside it",
           requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let t = try await ctx.workspace(d, "Anchor row", tree: [("a", []), ("b", [])])
      let page = try ctx.unwrap(t["b"], "page b")
      try await ctx.waitUntil("the page's row", timeout: 5) { UIAnchors.frame("tabRow.row.\(page)", in: w) != nil }
      let row = try ctx.unwrap(UIAnchors.frame("tabRow.row.\(page)", in: w), "the page's row")
      try await ctx.env.ensureForeground(w)
      await E2EInput.hover(to: NSPoint(x: row.midX, y: row.midY), in: w)
      try await ctx.waitUntil("the row's ⋯ or Done", timeout: 3) {
        UIAnchors.frame("tabRow.options.\(page)", in: w) != nil || UIAnchors.frame("tabRow.done.\(page)", in: w) != nil
      }
      let button = try ctx.unwrap(UIAnchors.frame("tabRow.options.\(page)", in: w) ?? UIAnchors.frame("tabRow.done.\(page)", in: w),
                                  "the row's ⋯ or Done")
      ctx.expect(row.insetBy(dx: -1, dy: -1).contains(button), "the row's ⋯ or Done is inside the row's frame (\(row) ⊇ \(button))")
      let other = try ctx.unwrap(t["a"], "page a")
      ctx.expect(UIAnchors.frame("tabRow.row.\(other)", in: w).map { !$0.intersects(button) } ?? false, "and not inside the other page's row")
    }
  }
}
