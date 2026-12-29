#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A Junk drawer from an earlier build draws its own glyph (`SpecialWorkspaceGlyph`) wherever its icon shows, until the
/// person picks another icon. The pictures come from here, in Light and Dark: its title, its settings and its row in the
/// search bar. Pictures, so their own suite, run only when named (`special-workspace-icons`); the routine check is
/// `ui/special workspace icons: a kept Junk drawer's title…` below.
final class UISpecialWorkspaceIconSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("special-workspace-icons", explicitOnly: true) { s in
      s.summary = "A kept Junk drawer's glyph in the sidebar title, its settings and the search bar, light and dark (pictures)."
      UISuites().addSpecialWorkspaceIconTests(s)
    }]
  }
}

extension UISuites {
  /// A kept Junk drawer's title draws its glyph, never the emoji stored as its icon (`Workspace.junkDrawerIcon`).
  /// A person's workspace with that same icon draws the emoji in the same place; the drawer's title must look clearly
  /// different there (its glyph, `WorkspaceIconOrGlyph`). No reference picture: one window, one appearance, the two
  /// titles' icons compared.
  func addAgentsTitleGlyphTest(_ s: E2ESuite) {
    s.test("special workspace icons: a kept Junk drawer's title draws its own glyph, not the emoji it has stored",
           timeout: 60, requires: [.shellDriver, .captures]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let rowWasOn = app.preferences.enableWorkspaceRow
      let previous = app.currentWorkspace
      app.preferences.enableWorkspaceRow = true
      app.workspaceRowSettingChanged()
      let drawer = Workspace(id: Workspace.junkDrawerID, title: Workspace.junkDrawerTitle, icon: Workspace.junkDrawerIcon)
      app.library.addToWorkspaces(drawer)
      ctx.expect(SpecialWorkspaceGlyph.glyph(for: drawer) != nil, "a kept Junk drawer has a glyph")
      let emoji = app.actions.createWorkspace(title: "Emoji", icon: Workspace.junkDrawerIcon, goTo: false)
      ctx.onCleanup {
        if let previous { app.pickWorkspace(previous) }
        app.actions.deleteWorkspace(emoji, undoable: false, userInitiated: false)
        app.library.removeFromWorkspaces(drawer)
        app.preferences.enableWorkspaceRow = rowWasOn
        app.workspaceRowSettingChanged()
      }
      /// The title's icon (the pointer away, so it shows the icon, not the chevron): a 14 pt square at its center, clear
      /// of the name beside it.
      @MainActor func titleIcon(_ ws: Workspace) async throws -> E2ERegion {
        app.pickWorkspace(ws)
        try await ctx.waitUntil("\(ws.displayTitle) is current", timeout: 5) { app.currentWorkspace === ws }
        await E2EInput.hover(to: NSPoint(x: w.frame.width - 40, y: w.frame.height / 2), in: w)
        await ctx.sleep(0.8)
        let icon = try ctx.unwrap(E2EViewFrames.frame("workspaceRow.icon", in: w), "\(ws.displayTitle)'s title icon")
        let image = try ctx.unwrap(ctx.capture(w, "title-\(ws === drawer ? "junk-drawer" : "emoji")"), "window capture")
        let square = NSRect(x: (icon.midX - 7).rounded(), y: (icon.midY - 7).rounded(), width: 14, height: 14)
        return try ctx.unwrap(E2ERegion(image, square, windowHeight: w.frame.height, scale: CGFloat(image.width) / w.frame.width),
                              "\(ws.displayTitle)'s title icon pixels")
      }
      let plain = try await titleIcon(emoji)
      let own = try await titleIcon(drawer)
      try ctx.require(own.count == plain.count, "the two icons cut to the same size", "\(own.count) vs \(plain.count) pixels")
      let differing = own.fractionDiffering(from: plain, by: 24)
      ctx.log(String(format: "the drawer's title icon against a workspace drawing the emoji: %.1f %% of pixels differ", differing * 100))
      ctx.expect(differing > 0.02, "the Junk drawer's title draws its glyph, not the emoji",
                 String(format: "%.1f %% of the icon differs", differing * 100))
    }
  }

  func addSpecialWorkspaceIconTests(_ s: E2ESuite) {
    // A Junk drawer from an earlier build keeps its own glyph wherever its icon shows, until the person picks another icon.
    s.test("special workspace icons: a Junk drawer kept from an earlier build draws its glyph, and an icon picked for it instead; Light and Dark",
           timeout: 120, requires: [.shellDriver, .fixtures]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let (appearanceWas, schemeWas) = (NSApp.appearance, app.colorScheme)
      let previous = app.currentWorkspace
      try workspaceRowOn(ctx, app)
      let drawer = Workspace(id: Workspace.junkDrawerID, title: Workspace.junkDrawerTitle, icon: Workspace.junkDrawerIcon)
      app.library.addToWorkspaces(drawer)
      ctx.onCleanup {
        drawer.liveState.editingAttribute = nil
        if let previous { app.pickWorkspace(previous) }
        app.library.removeFromWorkspaces(drawer)
        NSApp.appearance = appearanceWas
        app.colorScheme = schemeWas
      }
      app.pickWorkspace(drawer)
      try await ctx.waitUntil("Junk drawer is current", timeout: 5) { app.currentWorkspace === drawer }
      ctx.expectEqual(SpecialWorkspaceGlyph.glyph(for: drawer), .e6, "its own glyph")
      for dark in [false, true] {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        app.colorScheme = dark ? .dark : .light
        await E2EInput.hover(to: NSPoint(x: w.frame.width - 40, y: w.frame.height / 2), in: w)
        await ctx.sleep(0.8)
        _ = ctx.capture(w, "junk-drawer-kept-\(dark ? "dark" : "light")")
      }
      drawer.liveState.editingAttribute = .settings
      try await ctx.waitUntil("its settings open", timeout: 3) {
        NSApp.windows.contains { $0.isVisible && E2EViewFrames.frame("workspaceSettings.icon", in: $0) != nil }
      }
      await ctx.sleep(0.5)
      E2EWindowHelpers.captureWithPopovers(ctx, w, "junk-drawer-kept-settings")
      drawer.liveState.editingAttribute = nil
      app.actions.editWorkspace(drawer, title: drawer.title ?? "", icon: "🗂️")
      ctx.expect(SpecialWorkspaceGlyph.glyph(for: drawer) == nil, "the picked icon shows as any workspace's")
    }

    s.test("special workspace icons: the search bar's row for a kept Junk drawer draws its glyph, not the stored emoji; Light and Dark",
           timeout: 120, requires: [.shellDriver, .foreground, .commandDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let (appearanceWas, schemeWas) = (NSApp.appearance, app.colorScheme)
      let drawer = Workspace(id: Workspace.junkDrawerID, title: Workspace.junkDrawerTitle, icon: Workspace.junkDrawerIcon)
      app.library.addToWorkspaces(drawer)
      ctx.onCleanup {
        system.env.modals.dismiss()
        app.library.removeFromWorkspaces(drawer)
        NSApp.appearance = appearanceWas
        app.colorScheme = schemeWas
      }
      // Every list of workspaces (the search bar, Move to workspace, archived, ⌃Tab) draws a summary's icon.
      let summary = try ctx.unwrap(system.env.context.workspaces.first { $0.id == drawer.id }, "the Junk drawer's summary")
      let glyph = SpecialWorkspaceGlyph.glyph(for: drawer).map { IconSpec.workspaceGlyph($0.rawValue) }
      ctx.expectEqual(summary.iconSpec, glyph, "its list icon is its glyph")
      for dark in [false, true] {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        app.colorScheme = dark ? .dark : .light
        await ctx.sleep(0.6)
        system.env.modals.dismiss()
        try await ctx.waitUntil("closed", timeout: 3) { system.currentLazySearchModel == nil }
        system.env.presentLazySearch()
        try await ctx.waitUntil("search bar open", timeout: 3) { system.currentLazySearchModel != nil }
        try await ctx.waitUntil("the field has the keys", timeout: 3) { w.firstResponder is NSTextView }
        let model = try ctx.unwrap(system.currentLazySearchModel, "the bar's model")
        await E2EInput.type(Workspace.junkDrawerTitle, in: w)
        try await ctx.waitUntil("the Junk drawer's row", timeout: 5) { model.flatOptions.contains { $0.action == .workspace(drawer.id) } }
        let row = try ctx.unwrap(model.flatOptions.first { $0.action == .workspace(drawer.id) }, "the Junk drawer's row")
        ctx.expectEqual(row.icon, glyph, "its row draws its glyph")
        await ctx.sleep(0.6)
        _ = ctx.capture(w, "search-junk-drawer-\(dark ? "dark" : "light")")
      }
    }
  }
}
