#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// `dew connect` and Settings › AI › "AI agents", on a made-up home folder with
/// every agent's folder in it: the person's own agents' settings are never touched by a run.
extension UISuites {
  func addDewConnectTests(_ s: E2ESuite) {
    // Without `dew mcp` (a build without the private repository, `DewConnectModel.mcpAvailable`): skills only, and --mcp
    // is refused.
    s.test("dew cli: dew connect links the skill for agents with a shell, adds dew mcp to Claude Desktop, and disconnect takes out only Dew's",
           requires: [.shellDriver]) { [self] ctx in
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let (dewArgs, scratch) = try await dewTool(ctx, delegate)
      @MainActor func dew(_ args: String...) async -> DewResult { await dewArgs(args) }
      let home = try fakeHome(ctx, in: scratch)
      @MainActor func read(_ path: String) -> String? { try? String(contentsOf: home.appendingPathComponent(path), encoding: .utf8) }
      @MainActor func link(_ path: String) -> String? { try? FileManager.default.destinationOfSymbolicLink(atPath: home.appendingPathComponent(path).path) }
      let codexBefore = read(".codex/config.toml"), cursorBefore = read(".cursor/mcp.json")

      // In a terminal it asks once; "n" changes nothing.
      let declined = await inTerminal(ctx, delegate, ["connect"], answer: "n")
      ctx.expect(declined.output.contains("Connecting Dew to") && declined.output.contains("Go ahead? [y/N]") && declined.output.contains("Nothing changed."),
                 "the plan, the question, and no", declined.output)
      ctx.expect(link(".claude/skills/dew") == nil, "nothing was linked")

      // Not in a terminal, and no --yes: the plan, and nothing changes.
      let unasked = await dew("connect")
      ctx.expectEqual(unasked.status, 2, "dew connect without --yes")
      ctx.expect(unasked.stderr.contains("Connecting Dew to") && unasked.stderr.contains("--yes"), "it shows the plan and says how", unasked.stderr)
      ctx.expect(link(".claude/skills/dew") == nil, "nothing was linked")

      let planned = await dew("connect", "--dry-run")
      let plan = try ctx.unwrap(planned.json as? [String: Any], "the plan as data: \(planned.stderr)")
      ctx.expectEqual(plan["status"] as? String, "planned", "there's something to do")
      ctx.expectEqual(plan["agents"] as? [String], DewConnect.Agent.allCases.map(\.rawValue), "every agent's folder was found")
      let steps = (plan["steps"] as? [[String: Any]] ?? []).map { step in
        let agents = (step["agents"] as? [String] ?? []).joined(separator: "+")
        return "\(agents.isEmpty ? "command" : agents) \(step["kind"] as? String ?? "") \(step["action"] as? String ?? "")"
      }
      let others = DewConnect.Agent.allCases.filter { $0.hasShell && $0 != .claudeCode }.map(\.rawValue).joined(separator: "+")
      let mcp = DewConnectModel.mcpAvailable
      ctx.expectEqual(steps, ["command command add", "claude-code skill add", "\(others) skill add"] + (mcp ? ["claude-desktop mcp add"] : []),
                      "the skill for agents with a shell (one link for all but Claude Code), the MCP server for Claude Desktop")
      if mcp { ctx.expect((plan["text"] as? String)?.contains("tools would load into every conversation") == true, "the plan says why") }

      let fingerprint = try ctx.unwrap(plan["fingerprint"] as? String, "the plan's fingerprint")
      let done = await dew("connect", "--yes", "--expect", fingerprint)
      ctx.expectEqual(done.status, 0, "dew connect --yes: \(done.stderr)")
      let copy = DewAgentGuide.skillCopy(in: delegate.options.resolvedUserDataDirectory)
      for folder in [".claude/skills/dew", ".agents/skills/dew"] {
        ctx.expectEqual(link(folder), copy.path, "\(folder) links to the app's copy")
      }
      let skill = (await dew("skill")).json as? [String: Any]
      ctx.expectEqual(read(".claude/skills/dew/SKILL.md"), skill?["skill"] as? String, "which is this Dew's skill")
      let tool = home.appendingPathComponent(".local/bin/dew")
      ctx.expectEqual(try? FileManager.default.destinationOfSymbolicLink(atPath: tool.path), DewInstaller.tool(inApp: Bundle.main.bundleURL).path, "dew is on the PATH")
      let desktopPath = "Library/Application Support/Claude/claude_desktop_config.json"
      let desktopBefore = read(desktopPath)
      if !mcp {
        ctx.expectEqual(read(desktopPath), desktopBefore, "Claude Desktop's settings weren't touched")
        ctx.expectEqual((await dew("connect", "--mcp", "--yes")).status, 2, "no --mcp without dew mcp")
        ctx.expectEqual((await dew("connect", "claude-desktop", "--yes")).status, 2, "nor Claude Desktop, which needs it")
      }
      let desktop = (try? JSONSerialization.jsonObject(with: Data((read(desktopPath) ?? "").utf8))) as? [String: Any]
      if mcp {
      ctx.expectEqual(((desktop?["mcpServers"] as? [String: Any])?["dew"] as? [String: Any])?["command"] as? String, tool.path,
                      "Claude Desktop runs dew mcp from the link")
      ctx.expectEqual(((desktop?["mcpServers"] as? [String: Any])?["dew"] as? [String: Any])?["args"] as? [String],
                      ["--profile", delegate.options.resolvedUserDataDirectory.path, "mcp"], "against this run's profile")
      ctx.expectEqual(desktop?["globalShortcut"] as? String, "Alt+Space", "its other settings stay")
      let beside = (try? FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent("Library/Application Support/Claude").path)) ?? []
      ctx.expectEqual(beside, ["claude_desktop_config.json"], "no copy beside it")
      let backups = delegate.options.resolvedUserDataDirectory.appendingPathComponent("agent-backups")
      let kept = (try? FileManager.default.contentsOfDirectory(atPath: backups.path)) ?? []
      ctx.expect(kept.contains { $0.hasPrefix("claude_desktop_config.json-") }, "the file it was is kept in Dew's folder", "\(kept)")
      ctx.onCleanup { try? FileManager.default.removeItem(at: backups) }
      }
      ctx.expectEqual(read(".codex/config.toml"), codexBefore, "Codex's settings weren't touched (it has a shell)")
      ctx.expectEqual(read(".cursor/mcp.json"), cursorBefore, "nor Cursor's")
      ctx.expectEqual((await dew("connect", "--dry-run")).json.flatMap { ($0 as? [String: Any])?["status"] as? String }, "unchanged", "again: nothing to do")

      // A plan that isn't the one shown isn't done.
      let stale = mcp ? ["connect", "--mcp", "--yes", "--expect", "0000"] : ["disconnect", "--yes", "--expect", "0000"]
      ctx.expectEqual((await dewArgs(stale)).status, 1, "a stale --expect")
      ctx.expect(link(".claude/skills/dew") != nil, "still linked")
      ctx.expectEqual(read(".codex/config.toml"), codexBefore, "nothing changed")

      if mcp {
      let everywhere = await dew("connect", "--mcp", "--yes")
      ctx.expectEqual(everywhere.status, 0, "dew connect --mcp: \(everywhere.stderr)")
      let codex = read(".codex/config.toml") ?? ""
      ctx.expect(codex.hasPrefix(codexBefore ?? "?") && codex.contains("[mcp_servers.dew]\ncommand = \"\(tool.path)\""), "Codex: a table added after the rest", codex)
      let cursor = read(".cursor/mcp.json") ?? ""
      ctx.expect(cursor.contains("// servers I added") && cursor.contains("\"dew\": {"), "Cursor: its comment kept, dew added", cursor)
      }

      let gone = await inTerminal(ctx, delegate, ["disconnect"], answer: "y")
      ctx.expectEqual(gone.status, 0, "dew disconnect, answered yes in a terminal: \(gone.output)")
      ctx.expect(gone.output.contains("Disconnecting Dew from") && gone.output.contains("skill removed from"), "it said what it took out", gone.output)
      ctx.expect(link(".claude/skills/dew") == nil && link(".agents/skills/dew") == nil, "the links are gone")
      ctx.expectEqual(read(".codex/config.toml"), codexBefore, "Codex's file is as it was")
      ctx.expectEqual(read(".cursor/mcp.json"), cursorBefore, "Cursor's too")
      ctx.expectEqual(read(".gemini/skills/other/SKILL.md"), "someone else's", "another skill stays")
    }

    s.test("dew cli: Settings' agent rows sit under the switch, one per place Dew writes, and each connects or disconnects it at once",
           requires: [.shellDriver, .captures]) { [self] ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("dew-e2e-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
      let home = try fakeHome(ctx, in: scratch, agents: [".claude", ".codex", ".cursor", ".gemini", "Library/Application Support/Claude"])
      let on = app.preferences.allowCommandLineControl
      let fullAccess = app.preferences.agentsFullAccess
      ctx.onCleanup {
        app.setBoolPreference(.agentsFullAccess, fullAccess)
        app.setBoolPreference(.allowCommandLineControl, on)
        env.modals.dismiss()
        try? FileManager.default.removeItem(at: scratch)
      }
      @MainActor func link(_ path: String) -> String? { try? FileManager.default.destinationOfSymbolicLink(atPath: home.appendingPathComponent(path).path) }
      let desktop = home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
      @MainActor func desktopHasDew() -> Bool { (try? String(contentsOf: desktop, encoding: .utf8))?.contains("\"dew\"") == true }
      @MainActor func flip(_ id: String) async throws {
        let frame = try await ctx.visibleControl("preferences.toggle.connect.\(id)", in: w, "the \(id) switch", scrollingIn: "preferences.connectedAgents.list")
        await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w)
      }
      // Claude Desktop's row and the MCP server's are the private repository's (`DewConnectModel.mcpAvailable`).
      let mcp = DewConnectModel.mcpAvailable
      @MainActor func shot(_ name: String, last: String? = nil) async {
        await agentsGroupShot(ctx, w, name, last: last)
      }

      app.setBoolPreference(.allowCommandLineControl, true)
      env.modals.present(.accountPreferences(AgentAccessE2E.page))
      // In Connected agents (Manage on the switch): the dew command first, then a row per place (Claude Code's folder, the
      // one the others share, Claude Desktop's file where there's MCP), then the MCP server for every agent.
      app.setBoolPreference(.agentsFullAccess, false)
      ctx.expect(E2EViewFrames.frame("preferences.toggle.agentsFullAccess", in: w) == nil, "Full access isn't on the page: it's in Manage")
      try await ctx.openSettingsSheet("agents.manage", sheet: AISettingsSheets.connectedAgents, on: AgentAccessE2E.pageID, in: w)
      // Full access at the sheet's top, above the dew command: the person's click turns it on and off.
      _ = try await ctx.visibleControl("preferences.toggle.agentsFullAccess", in: w, "Full access", scrollingIn: "preferences.connectedAgents.list")
      let command = try await ctx.visibleControl("preferences.button.dewConnectInstall", in: w, "the dew command's Install button", scrollingIn: "preferences.connectedAgents.list")
      // Read together, in the window's coordinates (y up).
      let full = try ctx.unwrap(E2EViewFrames.frame("preferences.toggle.agentsFullAccess", in: w), "Full access's switch")
      ctx.expect(full.minY > command.maxY, "Full access sits above the dew command", "\(NSStringFromRect(full)) \(NSStringFromRect(command))")
      for value in [true, false] {
        let toggle = try await ctx.visibleControl("preferences.toggle.agentsFullAccess", in: w, "Full access", scrollingIn: "preferences.connectedAgents.list")
        await E2EInput.click(at: NSPoint(x: toggle.midX, y: toggle.midY), in: w)
        try await ctx.waitUntil("Full access \(value ? "on" : "off")", timeout: 3) { app.preferences.agentsFullAccess == value }
      }
      _ = try await ctx.visibleControl("preferences.button.dewConnectInstall", in: w, "the dew command's Install button", scrollingIn: "preferences.connectedAgents.list")
      for id in ["skill.claude", "skill.agents"] + (mcp ? ["mcp.claude-desktop", "mcp"] : []) {
        _ = try await ctx.visibleControl("preferences.toggle.connect.\(id)", in: w, "the \(id) switch", scrollingIn: "preferences.connectedAgents.list")
      }
      ctx.expect(E2EViewFrames.frame("preferences.button.dewConnect", in: w) == nil, "no Connect… button: the rows are under the switch")
      if !mcp {
        ctx.expect(E2EViewFrames.frame("preferences.toggle.connect.mcp", in: w) == nil, "no MCP row without dew mcp")
      }
      await shot("connect-1-nothing-connected")

      try await flip("skill.agents")
      try await ctx.waitUntil("the shared folder's link was made", timeout: 8) { link(".agents/skills/dew") != nil }
      ctx.expect(link(".claude/skills/dew") == nil, "and nothing else")
      if mcp {
        try await flip("mcp.claude-desktop")
        try await ctx.waitUntil("Claude Desktop's entry was added", timeout: 8) { desktopHasDew() }
      }
      await shot("connect-2-codex-group-and-claude-desktop")

      try await flip("skill.agents")
      try await ctx.waitUntil("the shared link went with its group", timeout: 8) { link(".agents/skills/dew") == nil }
      if mcp { ctx.expect(desktopHasDew(), "Claude Desktop's stays") }
      await shot("connect-3-shared-group-disconnected")

      // A settings file Dew can't read: its row says so and can't change; the others still work.
      if mcp { try "{ oops".write(to: desktop, atomically: true, encoding: .utf8) }
      try await flip("skill.claude")
      try await ctx.waitUntil("Claude Code's link was made", timeout: 8) { link(".claude/skills/dew") != nil }
      if mcp {
        try await flip("mcp.claude-desktop")
        try await Task.sleep(nanoseconds: 800_000_000)
        ctx.expectEqual(try? String(contentsOf: desktop, encoding: .utf8), "{ oops", "the file Dew can't read wasn't touched")
        await shot("connect-4-unreadable-settings")
      }

      // Off: only the switch (no Manage); nothing is disconnected.
      try await ctx.closeSettingsSheet(AISettingsSheets.connectedAgents, in: w)
      let main = try await ctx.visibleControl("preferences.toggle.commandLine", in: w, "the main switch", scrollingIn: AgentAccessE2E.list)
      await E2EInput.click(at: NSPoint(x: main.midX, y: main.midY), in: w)
      try await ctx.waitUntil("the switch went off", timeout: 3) { !app.preferences.allowCommandLineControl }
      try await ctx.waitUntil("Manage went", timeout: 3) { E2EViewFrames.frame("preferences.button.agents.manage", in: w) == nil }
      ctx.expect(link(".claude/skills/dew") != nil, "Claude Code is still connected")
      await shot("connect-5-switch-off", last: "preferences.toggle.commandLine")
    }
    s.test("dew cli: a skill copy the person edited isn't updated at launch, and Settings lists it with Replace",
           requires: [.shellDriver, .captures]) { [self] ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("dew-e2e-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
      let home = try fakeHome(ctx, in: scratch, agents: [".claude", ".codex"])
      let on = app.preferences.allowCommandLineControl
      let appearance = NSApp.appearance
      ctx.onCleanup {
        NSApp.appearance = appearance
        app.setBoolPreference(.allowCommandLineControl, on)
        env.modals.dismiss()
        try? FileManager.default.removeItem(at: scratch)
      }
      // A copy from `dew skill install` with a line the person added: this Dew's version, so not Dew's to rewrite.
      let dew = DewCommands.thisDew()
      let file = home.appendingPathComponent(".claude/skills/dew/SKILL.md")
      let edited = dew.skillText + "\nOpen pages with --background.\n"
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try edited.write(to: file, atomically: true, encoding: .utf8)
      let scope = DewSkillCopies.Scope(machine: DewConnectModel.machine(environment: [:]), projects: .under(home))
      ctx.expectEqual(DewSkillCopies.refresh(dew: dew, scope: scope).map(\.state), [.edited], "a launch's look leaves it")
      ctx.expectEqual(try? String(contentsOf: file, encoding: .utf8), edited, "as the person left it")

      app.setBoolPreference(.allowCommandLineControl, true)
      env.modals.present(.accountPreferences(AgentAccessE2E.page))
      try await ctx.openSettingsSheet("agents.manage", sheet: AISettingsSheets.connectedAgents, on: AgentAccessE2E.pageID, in: w)
      let replace = "preferences.button.dewSkillReplace.~/.claude/skills/dew"
      _ = try await ctx.visibleControl(replace, in: w, "the edited copy's Replace button", scrollingIn: "preferences.connectedAgents.list")
      for dark in [false, true] {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        await agentsGroupShot(ctx, w, "skill-copy-1-edited-\(dark ? "dark" : "light")")
      }
      NSApp.appearance = appearance
      let button = try await ctx.visibleControl(replace, in: w, "the edited copy's Replace button", scrollingIn: "preferences.connectedAgents.list")
      await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: w)
      try await ctx.waitUntil("the copy is this Dew's skill", timeout: 5) { (try? String(contentsOf: file, encoding: .utf8)) == dew.skillText }
      try await ctx.waitUntil("its row went", timeout: 3) { E2EViewFrames.frame(replace, in: w) == nil }
      for dark in [false, true] {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        await agentsGroupShot(ctx, w, "skill-copy-2-replaced-\(dark ? "dark" : "light")")
      }
      ctx.expectEqual(DewSkillCopies.refresh(dew: dew, scope: scope).map(\.state), [.current], "recorded: the next update rewrites it")
    }
  }

  /// Connected agents' sheet, scrolled to its end (nothing under its bottom fade), cropped to it; with the sheet closed,
  /// Settings' AI page (Advanced without AI) at its end. `last` defaults to the sheet's last row.
  @MainActor
  func agentsGroupShot(_ ctx: E2EContext, _ w: NSWindow, _ name: String, last: String? = nil) async {
    let last = last ?? (DewConnectModel.mcpAvailable ? "preferences.toggle.connect.mcp" : "preferences.toggle.connect.skill.agents")
    let open = E2EViewFrames.frame("preferences.sheet.\(AISettingsSheets.connectedAgents)", in: w) != nil
    let listID = open ? "preferences.connectedAgents.list" : AgentAccessE2E.list
    _ = try? await ctx.visibleControl(last, in: w, "the group's last row", scrollingIn: listID)
    if let list = E2EViewFrames.frame(listID, in: w) {
      E2EInput.scroll(dy: -2000, at: NSPoint(x: list.midX, y: list.midY), in: w)
    }
    try? await Task.sleep(nanoseconds: 600_000_000)
    guard let image = E2ECapture.windowImage(w), let content = w.contentView,
          let tabs = E2EViewFrames.frame(open ? "preferences.sheet.\(AISettingsSheets.connectedAgents)" : "preferences.category.General", in: w),
          let list = E2EViewFrames.frame(listID, in: w) else { return }
    let sheet = tabs.union(list).insetBy(dx: -40, dy: -24)
    let crop = NSRect(x: sheet.minX, y: sheet.minY, width: sheet.width, height: sheet.height + 46)
    let scale = CGFloat(image.width) / content.bounds.width
    let r = CGRect(x: crop.minX * scale, y: (content.bounds.height - crop.maxY) * scale, width: crop.width * scale, height: crop.height * scale)
    if let png = E2ECapture.pngData(image.cropping(to: r.integral) ?? image) { _ = ctx.attach(png, name: "\(name).png", allowedWhenPrivate: true) }
  }

  /// `dew` with a terminal (`script` gives it one), `answer` typed at its question.
  @MainActor
  func inTerminal(_ ctx: E2EContext, _ delegate: AppDelegate, _ args: [String], answer: String) async -> (status: Int32, output: String) {
    let tool = DewInstaller.tool(inApp: Bundle.main.bundleURL)
    let profile = delegate.options.resolvedUserDataDirectory.path
    return await withCheckedContinuation { continuation in
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
      process.arguments = ["-q", "/dev/null", tool.path, "--profile", profile, "--no-launch"] + args
      let input = Pipe(), output = Pipe()
      process.standardInput = input
      process.standardOutput = output
      process.standardError = output
      process.terminationHandler = { p in
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        continuation.resume(returning: (p.terminationStatus, text))
      }
      do {
        try process.run()
        input.fileHandleForWriting.write(Data((answer + "\n").utf8))
      } catch {
        continuation.resume(returning: (-1, "\(error)"))
      }
    }
  }
}

extension UISuites {
  /// A home folder with `agents`' folders and some settings of their own, used by `dew connect`, Settings and the dew cli tests instead of
  /// the person's, with `dew` going into its `.local/bin`.
  @MainActor
  func fakeHome(_ ctx: E2EContext, in scratch: URL, agents: [String]? = nil) throws -> URL {
    let home = scratch.appendingPathComponent("home", isDirectory: true)
    let files = FileManager.default
    let folders = agents ?? [".claude", ".codex", ".cursor", ".gemini/skills/other", ".config/opencode", ".codeium/windsurf",
                             "Library/Application Support/Code/User", "Library/Application Support/Claude"]
    for folder in folders { try files.createDirectory(at: home.appendingPathComponent(folder), withIntermediateDirectories: true) }
    func write(_ text: String, _ path: String) throws {
      guard files.fileExists(atPath: home.appendingPathComponent(path).deletingLastPathComponent().path) else { return }
      try text.write(to: home.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }
    try write("# my Codex settings\nmodel = \"o4\"\n\n[mcp_servers.other]\ncommand = \"other\"\n", ".codex/config.toml")
    try write("{\n  // servers I added\n  \"mcpServers\": {\n    \"other\": { \"command\": \"other\" },\n  },\n}\n", ".cursor/mcp.json")
    try write("someone else's", ".gemini/skills/other/SKILL.md")
    try write("{\n  \"globalShortcut\": \"Alt+Space\"\n}\n", "Library/Application Support/Claude/claude_desktop_config.json")
    DewConnectModel.homeOverride = home
    DewCommandInstall.directoriesOverride = [home.appendingPathComponent(".local/bin", isDirectory: true)]
    ctx.onCleanup {
      DewConnectModel.homeOverride = nil
      DewCommandInstall.directoriesOverride = nil
    }
    return home
  }
}
