#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Dew's own workspaces' tiles (Junk drawer, Agent hub) draw their glyph like the All workspaces box
/// (`SpecialWorkspaceGlyph`): quiet at rest, parts springing out on hover. The design's pictures come from here:
/// every glyph, picked and backup, in the real sidebar, at rest and hovered, in Light and Dark. Pictures, so their own
/// suite, run only when named (`special-workspace-icons`); the routine check is `ui/special workspace icons: the Agent
/// hub's title…` below.
final class UISpecialWorkspaceIconSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("special-workspace-icons", explicitOnly: true) { s in
      s.summary = "Junk drawer and Agent hub: every glyph and backup in the bottom bar, their active states and the sidebar title's, light and dark (pictures)."
      UISuites().addSpecialWorkspaceIconTests(s)
    }]
  }
}

extension UISuites {
  /// The Agent hub's title draws the hub's glyph, never the Dew Agent sparkle stored as its icon (`Workspace.agentsIcon`).
  /// A person's workspace with that same icon draws the sparkle in the same place; the
  /// hub's title must look clearly different there (its glyph, `WorkspaceIconOrGlyph`). No reference picture: one window,
  /// one appearance, the two titles' icons compared.
  func addAgentsTitleGlyphTest(_ s: E2ESuite) {
    s.test("special workspace icons: the Agent hub's title draws its own glyph, not the Dew Agent sparkle it had",
           timeout: 60, requires: [.shellDriver, .captures]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let rowWasOn = app.preferences.enableWorkspaceRow
      let previous = app.currentWorkspace
      app.preferences.enableWorkspaceRow = true
      app.workspaceRowSettingChanged()
      let agents = app.actions.ensureAgents()
      ctx.expect(SpecialWorkspaceGlyph.glyph(for: agents) != nil, "the Agent hub has a glyph")
      let sparkle = app.actions.createWorkspace(title: "Sparkle", icon: Workspace.agentsIcon, goTo: false)
      ctx.onCleanup {
        if let previous { app.pickWorkspace(previous) }
        app.actions.deleteWorkspace(sparkle, undoable: false, userInitiated: false)
        app.preferences.enableWorkspaceRow = rowWasOn
        app.workspaceRowSettingChanged()
      }
      /// The title's icon (the pointer away, so it shows the icon, not the chevron): a 14 pt square at its centre, clear
      /// of the name beside it.
      @MainActor func titleIcon(_ ws: Workspace) async throws -> E2ERegion {
        app.pickWorkspace(ws)
        try await ctx.waitUntil("\(ws.displayTitle) is current", timeout: 5) { app.currentWorkspace === ws }
        await E2EInput.hover(to: NSPoint(x: w.frame.width - 40, y: w.frame.height / 2), in: w)
        await ctx.sleep(0.8)
        let icon = try ctx.unwrap(E2EViewFrames.frame("workspaceRow.icon", in: w), "\(ws.displayTitle)'s title icon")
        let image = try ctx.unwrap(ctx.capture(w, "title-\(ws === agents ? "agents" : "sparkle")"), "window capture")
        let square = NSRect(x: (icon.midX - 7).rounded(), y: (icon.midY - 7).rounded(), width: 14, height: 14)
        return try ctx.unwrap(E2ERegion(image, square, windowHeight: w.frame.height, scale: CGFloat(image.width) / w.frame.width),
                              "\(ws.displayTitle)'s title icon pixels")
      }
      let drawnSparkle = try await titleIcon(sparkle)
      let hub = try await titleIcon(agents)
      try ctx.require(hub.count == drawnSparkle.count, "the two icons cut to the same size", "\(hub.count) vs \(drawnSparkle.count) pixels")
      let differing = hub.fractionDiffering(from: drawnSparkle, by: 24)
      ctx.log(String(format: "the hub's title icon against a workspace drawing the sparkle: %.1f %% of pixels differ", differing * 100))
      ctx.expect(differing > 0.02, "the Agent hub's title draws its glyph, not the sparkle",
                 String(format: "%.1f %% of the icon differs", differing * 100))
    }
  }

  func addSpecialWorkspaceIconTests(_ s: E2ESuite) {
    s.test("special workspace icons: Junk drawer and Agent hub draw their glyphs in the sidebar's bottom bar; the picked glyphs and their backups at rest and hovered, Light and Dark",
           timeout: 300, requires: [.shellDriver, .fixtures]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let choice = SpecialWorkspaceGlyphChoice.shared
      let (quickWas, agentsWas) = (choice.quick, choice.agents)
      let (appearanceWas, schemeWas) = (NSApp.appearance, app.colorScheme)
      // With the workspace row on, Dew's own sit in the sidebar's bottom bar, beside the All workspaces box.
      let rowWasOn = app.preferences.enableWorkspaceRow
      app.preferences.enableWorkspaceRow = true
      app.workspaceRowSettingChanged()
      let quick = app.actions.ensureQuick(), agents = app.actions.ensureAgents()
      ctx.onCleanup {
        choice.quick = quickWas
        choice.agents = agentsWas
        app.preferences.enableWorkspaceRow = rowWasOn
        app.workspaceRowSettingChanged()
        NSApp.appearance = appearanceWas
        app.colorScheme = schemeWas
      }

      @MainActor func tile(_ ws: Workspace) async throws -> NSRect {
        let id = "sidebar.bottomWorkspace.\(ws.id.uuidString)"
        try await ctx.waitUntil("\(ws.displayTitle)'s tile shows in the bottom bar", timeout: 5) { E2EViewFrames.frame(id, in: w) != nil }
        return try ctx.unwrap(E2EViewFrames.frame(id, in: w), "\(ws.displayTitle)'s tile")
      }
      /// A tile at rest (the pointer away), then hovered once its parts are out.
      @MainActor func shoot(_ ws: Workspace, _ name: String) async throws {
        let frame = try await tile(ws)
        await E2EInput.hover(to: NSPoint(x: frame.midX, y: frame.maxY + 220), in: w)
        await ctx.sleep(0.8)
        ctx.log("\(name): tile \(frame)")
        _ = ctx.capture(w, "\(name)-rest")
        await E2EInput.hover(to: NSPoint(x: frame.midX, y: frame.midY), in: w)
        await ctx.sleep(1.2)
        _ = ctx.capture(w, "\(name)-hovered")
        await E2EInput.hover(to: NSPoint(x: frame.midX, y: frame.maxY + 220), in: w)
        await ctx.sleep(0.6)
      }

      for dark in [false, true] {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        app.colorScheme = dark ? .dark : .light
        await ctx.sleep(0.6)
        let look = dark ? "dark" : "light"
        for glyph in SpecialWorkspaceGlyphChoice.quickGlyphs {
          choice.quick = glyph
          ctx.expectEqual(SpecialWorkspaceGlyph.glyph(for: quick), glyph, "Junk drawer draws \(glyph.rawValue)")
          try await shoot(quick, "\(glyph.rawValue)-quick-\(look)")
        }
        for glyph in SpecialWorkspaceGlyphChoice.agentsGlyphs {
          choice.agents = glyph
          ctx.expectEqual(SpecialWorkspaceGlyph.glyph(for: agents), glyph, "Agent hub draws \(glyph.rawValue)")
          try await shoot(agents, "\(glyph.rawValue)-agents-\(look)")
        }
      }
    }

    s.test("special workspace icons: active states: Junk drawer empty, with pages and current; Agent hub idle, working, needing the person and current; Light and Dark",
           timeout: 400, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let choice = SpecialWorkspaceGlyphChoice.shared
      let (quickWas, agentsWas) = (choice.quick, choice.agents)
      let (appearanceWas, schemeWas) = (NSApp.appearance, app.colorScheme)
      let rowWasOn = app.preferences.enableWorkspaceRow
      let previous = app.currentWorkspace
      app.preferences.enableWorkspaceRow = true
      app.workspaceRowSettingChanged()
      let quick = app.actions.ensureQuick(), agents = app.actions.ensureAgents()
      var quickPage: BrowserTab?
      let thread = AgentThread(title: "Icon states", sourceWorkspaceID: nil, sourceProfileID: nil, surface: .hub)
      ctx.onCleanup {
        choice.quick = quickWas
        choice.agents = agentsWas
        app.library.removeAgentThread(thread.id)
        if let quickPage { app.actions.removeTab(quickPage, userInitiated: false, canUndo: false) }
        if let previous { app.pickWorkspace(previous) }
        app.preferences.enableWorkspaceRow = rowWasOn
        app.workspaceRowSettingChanged()
        NSApp.appearance = appearanceWas
        app.colorScheme = schemeWas
      }
      // Quick's own pages are never closed: its empty look is shot only when it starts empty.
      let quickStartsEmpty = quick.tabs.isEmpty
      ctx.log("Junk drawer starts with \(quick.tabs.count) pages")
      // A workspace of the person's is current, so none of Dew's own is selected unless a state says so.
      let home = try await ctx.workspace(d, "Icon states home", tree: [("a", [])])
      @MainActor func goHome() async { if let ws = app.library.workspaces.first(where: { $0.id.uuidString == home.ws }) { app.pickWorkspace(ws) }; await ctx.sleep(0.4) }
      await goHome()

      @MainActor func shoot(_ ws: Workspace, _ name: String) async throws {
        let id = "sidebar.bottomWorkspace.\(ws.id.uuidString)"
        try await ctx.waitUntil("\(ws.displayTitle)'s tile shows in the bottom bar", timeout: 5) { E2EViewFrames.frame(id, in: w) != nil }
        let frame = try ctx.unwrap(E2EViewFrames.frame(id, in: w), "\(ws.displayTitle)'s tile")
        await E2EInput.hover(to: NSPoint(x: frame.midX, y: frame.maxY + 220), in: w)
        await ctx.sleep(0.8)
        ctx.log("\(name): tile \(frame), grayed \(ws.isGrayedOut), needs you \(ws.agentsNeedYou), badge \(ws.showBadge)")
        _ = ctx.capture(w, name)
      }
      @MainActor func current(_ ws: Workspace, _ name: String) async throws {
        app.pickWorkspace(ws)
        await ctx.sleep(0.5)
        try await shoot(ws, name)
        await goHome()
      }

      for dark in [false, true] {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        app.colorScheme = dark ? .dark : .light
        await ctx.sleep(0.6)
        let look = dark ? "dark" : "light"

        for glyph in SpecialWorkspaceGlyphChoice.quickGlyphs {
          choice.quick = glyph
          if let page = quickPage { app.actions.removeTab(page, userInitiated: false, canUndo: false); quickPage = nil }
          if quickStartsEmpty {
            try await ctx.waitUntil("Junk drawer is empty", timeout: 3) { quick.isGrayedOut }
            try await shoot(quick, "\(glyph.rawValue)-quick-empty-\(look)")
          }
          quickPage = app.actions.createTab(in: quick, url: try ctx.fixture("/nav/b.html"))
          try await ctx.waitUntil("Junk drawer holds a page", timeout: 3) { !quick.isGrayedOut }
          try await shoot(quick, "\(glyph.rawValue)-quick-pages-\(look)")
          try await current(quick, "\(glyph.rawValue)-quick-current-\(look)")
        }

        for glyph in SpecialWorkspaceGlyphChoice.agentsGlyphs {
          choice.agents = glyph
          app.library.removeAgentThread(thread.id)
          try await ctx.waitUntil("no agent works", timeout: 3) { agents.isGrayedOut && !agents.agentsNeedYou }
          try await shoot(agents, "\(glyph.rawValue)-agents-idle-\(look)")
          app.library.addAgentThread(thread)
          app.library.updateAgentThread(thread.id) { $0.state = .working }
          try await ctx.waitUntil("an agent works", timeout: 3) { !agents.isGrayedOut }
          try await shoot(agents, "\(glyph.rawValue)-agents-working-\(look)")
          app.library.updateAgentThread(thread.id) { $0.state = .needsYou }
          try await ctx.waitUntil("an agent needs the person", timeout: 3) { agents.agentsNeedYou }
          try await shoot(agents, "\(glyph.rawValue)-agents-needs-you-\(look)")
          app.library.updateAgentThread(thread.id) { $0.state = .working }
          try await current(agents, "\(glyph.rawValue)-agents-current-\(look)")
          app.library.removeAgentThread(thread.id)
        }
      }
    }

    // The Agent hub's title draws its own glyph, not the Dew Agent sparkle stored as its icon. The title
    // (and every place the name shows its icon, `WorkspaceIconOrGlyph`) draws the tile's glyph; these are its pictures.
    s.test("special workspace icons: the sidebar title draws the current glyph (Agent hub, Junk drawer), not its old icon; Light and Dark",
           timeout: 120, requires: [.shellDriver, .fixtures]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let (appearanceWas, schemeWas) = (NSApp.appearance, app.colorScheme)
      let rowWasOn = app.preferences.enableWorkspaceRow
      let previous = app.currentWorkspace
      app.preferences.enableWorkspaceRow = true
      app.workspaceRowSettingChanged()
      let quick = app.actions.ensureQuick(), agents = app.actions.ensureAgents()
      ctx.onCleanup {
        if let previous { app.pickWorkspace(previous) }
        app.preferences.enableWorkspaceRow = rowWasOn
        app.workspaceRowSettingChanged()
        NSApp.appearance = appearanceWas
        app.colorScheme = schemeWas
      }
      for dark in [false, true] {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        app.colorScheme = dark ? .dark : .light
        await ctx.sleep(0.6)
        for (ws, name) in [(agents, "agents"), (quick, "quick")] {
          app.pickWorkspace(ws)
          try await ctx.waitUntil("\(ws.displayTitle) is current", timeout: 5) { app.currentWorkspace === ws }
          ctx.expect(SpecialWorkspaceGlyph.glyph(for: ws) != nil, "\(ws.displayTitle) has a glyph")
          // The pointer away, so the title shows its icon, not the chevron.
          await E2EInput.hover(to: NSPoint(x: w.frame.width - 40, y: w.frame.height / 2), in: w)
          await ctx.sleep(0.8)
          let icon = try ctx.unwrap(E2EViewFrames.frame("workspaceRow.icon", in: w), "\(ws.displayTitle)'s title icon")
          ctx.log("title-\(name): icon \(icon)")
          _ = ctx.capture(w, "title-\(name)-\(dark ? "dark" : "light")")
        }
      }
    }

    s.test("special workspace icons: the search bar's workspace rows draw the current glyph (Agent hub, Junk drawer), not the old icon; Light and Dark",
           timeout: 120, requires: [.shellDriver, .foreground, .commandDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let (appearanceWas, schemeWas) = (NSApp.appearance, app.colorScheme)
      let quick = app.actions.ensureQuick(), agents = app.actions.ensureAgents()
      ctx.onCleanup {
        system.env.modals.dismiss()
        NSApp.appearance = appearanceWas
        app.colorScheme = schemeWas
      }
      // Every list of workspaces (the search bar, Move to workspace, archived, ⌃Tab) draws a summary's icon.
      for ws in [agents, quick] {
        let summary = try ctx.unwrap(system.env.context.workspaces.first { $0.id == ws.id }, "\(ws.displayTitle)'s summary")
        ctx.expectEqual(summary.iconSpec, SpecialWorkspaceGlyph.glyph(for: ws).map { IconSpec.workspaceGlyph($0.rawValue) }, "\(ws.displayTitle)'s list icon is its glyph")
      }
      for dark in [false, true] {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        app.colorScheme = dark ? .dark : .light
        await ctx.sleep(0.6)
        for (ws, typed, name) in [(agents, "Agent hub", "agents"), (quick, "Junk drawer", "quick")] {
          system.env.modals.dismiss()
          try await ctx.waitUntil("closed", timeout: 3) { system.currentLazySearchModel == nil }
          system.env.presentLazySearch()
          try await ctx.waitUntil("search bar open", timeout: 3) { system.currentLazySearchModel != nil }
          try await ctx.waitUntil("the field has the keys", timeout: 3) { w.firstResponder is NSTextView }
          let model = try ctx.unwrap(system.currentLazySearchModel, "the bar's model")
          await E2EInput.type(typed, in: w)
          try await ctx.waitUntil("\(ws.displayTitle)'s row", timeout: 5) {
            model.flatOptions.contains { $0.action == .workspace(ws.id) }
          }
          let row = try ctx.unwrap(model.flatOptions.first { $0.action == .workspace(ws.id) }, "\(ws.displayTitle)'s row")
          ctx.expectEqual(row.icon, SpecialWorkspaceGlyph.glyph(for: ws).map { IconSpec.workspaceGlyph($0.rawValue) }, "\(ws.displayTitle)'s row draws its glyph")
          await ctx.sleep(0.6)
          _ = ctx.capture(w, "search-\(name)-\(dark ? "dark" : "light")")
        }
      }
    }
  }
}
