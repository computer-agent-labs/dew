#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Dew's own workspace, Agent hub, draws its glyph (`SpecialWorkspaceGlyph`) in its line at the end of the workspace
/// picker and, while it's in front, in the bottom bar: quiet at rest, parts springing out on hover. The design's pictures
/// come from here:
/// every glyph, picked and backup, in the real sidebar, at rest and hovered, in Light and Dark. Pictures, so their own
/// suite, run only when named (`special-workspace-icons`); the routine check is `ui/special workspace icons: the Agent
/// hub's title…` below.
final class UISpecialWorkspaceIconSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("special-workspace-icons", explicitOnly: true) { s in
      s.summary = "Agent hub: every glyph and backup in the workspace picker, its active states, in the bottom bar and the sidebar title's, light and dark (pictures)."
      UISuites().addSpecialWorkspaceIconTests(s)
    }]
  }
}

extension UISuites {
  /// The Agent hub's title draws the hub's glyph, never the Dew mark stored as its icon (`Workspace.agentsIcon`).
  /// A person's workspace with that same icon draws the mark in the same place; the
  /// hub's title must look clearly different there (its glyph, `WorkspaceIconOrGlyph`). No reference picture: one window,
  /// one appearance, the two titles' icons compared.
  func addAgentsTitleGlyphTest(_ s: E2ESuite) {
    s.test("special workspace icons: the Agent hub's title draws its own glyph, not the Dew mark it has stored",
           timeout: 60, requires: [.shellDriver, .captures]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let rowWasOn = app.preferences.enableWorkspaceRow
      let previous = app.currentWorkspace
      app.preferences.enableWorkspaceRow = true
      app.workspaceRowSettingChanged()
      let agents = app.actions.ensureAgents()
      ctx.expect(SpecialWorkspaceGlyph.glyph(for: agents) != nil, "the Agent hub has a glyph")
      let mark = app.actions.createWorkspace(title: "Mark", icon: Workspace.agentsIcon, goTo: false)
      ctx.onCleanup {
        if let previous { app.pickWorkspace(previous) }
        app.actions.deleteWorkspace(mark, undoable: false, userInitiated: false)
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
        let image = try ctx.unwrap(ctx.capture(w, "title-\(ws === agents ? "agents" : "mark")"), "window capture")
        let square = NSRect(x: (icon.midX - 7).rounded(), y: (icon.midY - 7).rounded(), width: 14, height: 14)
        return try ctx.unwrap(E2ERegion(image, square, windowHeight: w.frame.height, scale: CGFloat(image.width) / w.frame.width),
                              "\(ws.displayTitle)'s title icon pixels")
      }
      let drawnMark = try await titleIcon(mark)
      let hub = try await titleIcon(agents)
      try ctx.require(hub.count == drawnMark.count, "the two icons cut to the same size", "\(hub.count) vs \(drawnMark.count) pixels")
      let differing = hub.fractionDiffering(from: drawnMark, by: 24)
      ctx.log(String(format: "the hub's title icon against a workspace drawing the mark: %.1f %% of pixels differ", differing * 100))
      ctx.expect(differing > 0.02, "the Agent hub's title draws its glyph, not the mark",
                 String(format: "%.1f %% of the icon differs", differing * 100))
    }
  }

  func addSpecialWorkspaceIconTests(_ s: E2ESuite) {
    s.test("special workspace icons: Agent hub draws its glyph in the workspace picker's last lines; the picked glyph and its backups at rest and hovered, Light and Dark",
           timeout: 300, requires: [.shellDriver, .fixtures]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let choice = SpecialWorkspaceGlyphChoice.shared
      let agentsWas = choice.agents
      let (appearanceWas, schemeWas) = (NSApp.appearance, app.colorScheme)
      try workspaceRowOn(ctx, app)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      let agents = app.actions.ensureAgents()
      ctx.onCleanup {
        if row.isVisible { row.dismiss() }
        choice.agents = agentsWas
        NSApp.appearance = appearanceWas
        app.colorScheme = schemeWas
      }

      /// Its line at rest (the pointer away), then hovered once its parts are out.
      @MainActor func shoot(_ name: String) async throws {
        let frame = try await agentsLine(ctx, w, row, agents)
        let away = NSPoint(x: w.frame.width - 40, y: w.frame.height / 2)
        await E2EInput.hover(to: away, in: w)
        await ctx.sleep(0.8)
        ctx.log("\(name): line \(frame)")
        _ = ctx.capture(w, "\(name)-rest")
        await E2EInput.hover(to: NSPoint(x: frame.midX, y: frame.midY), in: w)
        await ctx.sleep(1.2)
        _ = ctx.capture(w, "\(name)-hovered")
        await E2EInput.hover(to: away, in: w)
        await ctx.sleep(0.6)
      }

      for dark in [false, true] {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        app.colorScheme = dark ? .dark : .light
        await ctx.sleep(0.6)
        for glyph in SpecialWorkspaceGlyphChoice.agentsGlyphs {
          choice.agents = glyph
          ctx.expectEqual(SpecialWorkspaceGlyph.glyph(for: agents), glyph, "Agent hub draws \(glyph.rawValue)")
          try await shoot("\(glyph.rawValue)-agents-\(dark ? "dark" : "light")")
        }
      }
    }

    s.test("special workspace icons: active states: Agent hub idle, working and needing the person in the picker, and in front in the bottom bar; Light and Dark",
           timeout: 400, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let choice = SpecialWorkspaceGlyphChoice.shared
      let agentsWas = choice.agents
      let (appearanceWas, schemeWas) = (NSApp.appearance, app.colorScheme)
      let previous = app.currentWorkspace
      try workspaceRowOn(ctx, app)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      let agents = app.actions.ensureAgents()
      let thread = AgentThread(title: "Icon states", sourceWorkspaceID: nil, sourceProfileID: nil, surface: .hub)
      ctx.onCleanup {
        if row.isVisible { row.dismiss() }
        choice.agents = agentsWas
        app.library.removeAgentThread(thread.id)
        if let previous { app.pickWorkspace(previous) }
        NSApp.appearance = appearanceWas
        app.colorScheme = schemeWas
      }
      // A workspace of the person's is in front, so the hub is selected only where a state says so.
      let home = try await ctx.workspace(d, "Icon states home", tree: [("a", [])])
      let homeWorkspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == home.ws }, "home")
      let bar = "sidebar.bottomWorkspace.\(agents.id.uuidString)"

      @MainActor func shoot(_ name: String) async throws {
        let frame = try await agentsLine(ctx, w, row, agents)
        await E2EInput.hover(to: NSPoint(x: w.frame.width - 40, y: w.frame.height / 2), in: w)
        await ctx.sleep(0.8)
        ctx.log("\(name): line \(frame), grayed \(agents.isGrayedOut), needs you \(agents.agentsNeedYou), badge \(agents.showBadge)")
        _ = ctx.capture(w, name)
      }

      for dark in [false, true] {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        app.colorScheme = dark ? .dark : .light
        await ctx.sleep(0.6)
        let look = dark ? "dark" : "light"
        for glyph in SpecialWorkspaceGlyphChoice.agentsGlyphs {
          choice.agents = glyph
          app.library.removeAgentThread(thread.id)
          try await ctx.waitUntil("no agent works", timeout: 3) { agents.isGrayedOut && !agents.agentsNeedYou }
          ctx.expect(E2EViewFrames.frame(bar, in: w) == nil, "not in the bar while another workspace is in front")
          try await shoot("\(glyph.rawValue)-agents-idle-\(look)")
          app.library.addAgentThread(thread)
          app.library.updateAgentThread(thread.id) { $0.state = .working }
          try await ctx.waitUntil("an agent works", timeout: 3) { !agents.isGrayedOut }
          try await shoot("\(glyph.rawValue)-agents-working-\(look)")
          app.library.updateAgentThread(thread.id) { $0.state = .needsYou }
          try await ctx.waitUntil("an agent needs the person", timeout: 3) { agents.agentsNeedYou }
          try await shoot("\(glyph.rawValue)-agents-needs-you-\(look)")
          // The picker closed, its box says it.
          @MainActor func box() -> String { E2EViewFrames.tagged("sidebar.allWorkspaces", in: w)?.view.superview?.accessibilityLabel() ?? "" }
          ctx.expect(!box().contains("needs you"), "the open picker's line says it, not the box", box())
          row.dismiss()
          try await ctx.waitUntil("the box says an agent needs you", timeout: 3) { !row.isVisible && box().contains("an agent needs you") }
          await ctx.sleep(0.8)
          let drawn = E2EViewFrames.tagged("sidebar.allWorkspaces", in: w)?.view.superview?.layer?.sublayers ?? []
          ctx.expect(drawn.contains { !$0.isHidden && $0.contents != nil }, "the hand is drawn on the box")
          _ = ctx.capture(w, "\(glyph.rawValue)-agents-needs-you-box-\(look)")
          app.library.updateAgentThread(thread.id) { $0.state = .working }
          try await ctx.waitUntil("working, the box says nothing", timeout: 3) { !box().contains("needs you") }
          // In front, it's in the bar, in the middle.
          row.dismiss()
          app.pickWorkspace(agents)
          try await ctx.waitUntil("in front, it's in the bar", timeout: 5) { app.currentWorkspace === agents && E2EViewFrames.frame(bar, in: w) != nil }
          await E2EInput.hover(to: NSPoint(x: w.frame.width - 40, y: w.frame.height / 2), in: w)
          await ctx.sleep(0.8)
          _ = ctx.capture(w, "\(glyph.rawValue)-agents-current-\(look)")
          app.pickWorkspace(homeWorkspace)
          await ctx.sleep(0.4)
          app.library.removeAgentThread(thread.id)
        }
      }
    }

    // The Agent hub's title draws its own glyph, not the Dew mark stored as its icon. The title
    // (and every place the name shows its icon, `WorkspaceIconOrGlyph`) draws the tile's glyph; these are its pictures.
    s.test("special workspace icons: the sidebar title draws Agent hub's current glyph, not its old icon; Light and Dark",
           timeout: 120, requires: [.shellDriver, .fixtures]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let (appearanceWas, schemeWas) = (NSApp.appearance, app.colorScheme)
      let rowWasOn = app.preferences.enableWorkspaceRow
      let previous = app.currentWorkspace
      app.preferences.enableWorkspaceRow = true
      app.workspaceRowSettingChanged()
      let agents = app.actions.ensureAgents()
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
        app.pickWorkspace(agents)
        try await ctx.waitUntil("Agent hub is current", timeout: 5) { app.currentWorkspace === agents }
        ctx.expect(SpecialWorkspaceGlyph.glyph(for: agents) != nil, "Agent hub has a glyph")
        // The pointer away, so the title shows its icon, not the chevron.
        await E2EInput.hover(to: NSPoint(x: w.frame.width - 40, y: w.frame.height / 2), in: w)
        await ctx.sleep(0.8)
        let icon = try ctx.unwrap(E2EViewFrames.frame("workspaceRow.icon", in: w), "Agent hub's title icon")
        ctx.log("title-agents: icon \(icon)")
        _ = ctx.capture(w, "title-agents-\(dark ? "dark" : "light")")
      }
    }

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

    s.test("special workspace icons: the search bar's row for Agent hub draws its current glyph, not the old icon; Light and Dark",
           timeout: 120, requires: [.shellDriver, .foreground, .commandDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let (appearanceWas, schemeWas) = (NSApp.appearance, app.colorScheme)
      let agents = app.actions.ensureAgents()
      ctx.onCleanup {
        system.env.modals.dismiss()
        NSApp.appearance = appearanceWas
        app.colorScheme = schemeWas
      }
      // Every list of workspaces (the search bar, Move to workspace, archived, ⌃Tab) draws a summary's icon.
      let summary = try ctx.unwrap(system.env.context.workspaces.first { $0.id == agents.id }, "Agent hub's summary")
      let glyph = SpecialWorkspaceGlyph.glyph(for: agents).map { IconSpec.workspaceGlyph($0.rawValue) }
      ctx.expectEqual(summary.iconSpec, glyph, "Agent hub's list icon is its glyph")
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
        await E2EInput.type("Agent hub", in: w)
        try await ctx.waitUntil("Agent hub's row", timeout: 5) { model.flatOptions.contains { $0.action == .workspace(agents.id) } }
        let row = try ctx.unwrap(model.flatOptions.first { $0.action == .workspace(agents.id) }, "Agent hub's row")
        ctx.expectEqual(row.icon, glyph, "Agent hub's row draws its glyph")
        await ctx.sleep(0.6)
        _ = ctx.capture(w, "search-agents-\(dark ? "dark" : "light")")
      }
    }
  }
}

/// Agent hub's line at the end of the workspace picker (`WorkspacePickerFooter`), the picker opened when it's closed.
@MainActor private func agentsLine(_ ctx: E2EContext, _ w: NSWindow, _ row: WorkspaceRowController, _ agents: Workspace) async throws -> NSRect {
  if !row.isInteractive {
    row.pinOpen()
    try await ctx.waitUntil("the picker opens", timeout: 4) { row.isInteractive }
  }
  let id = "workspaceRow.pinned.\(agents.id.uuidString)"
  try await ctx.waitUntil("Agent hub's line in the picker", timeout: 3) { E2EViewFrames.frame(id, in: w) != nil }
  return try ctx.unwrap(E2EViewFrames.frame(id, in: w), "Agent hub's line")
}
