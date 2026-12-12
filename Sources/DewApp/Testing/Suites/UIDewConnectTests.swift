#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// `dew connect` and Settings › AI › "AI agents", on a made-up home folder with
/// every agent's folder in it: the person's own agents' settings are never touched by a run.
extension UISuites {
  func addDewConnectTests(_ s: E2ESuite) {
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
      ctx.expectEqual(steps, ["command command add", "claude-code skill add", "\(others) skill add", "claude-desktop mcp add"],
                      "the skill for agents with a shell (one link for all but Claude Code), the MCP server for Claude Desktop")
      ctx.expect((plan["text"] as? String)?.contains("tools would load into every conversation") == true, "the plan says why")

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
      let desktop = (try? JSONSerialization.jsonObject(with: Data((read(desktopPath) ?? "").utf8))) as? [String: Any]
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
      ctx.expectEqual(read(".codex/config.toml"), codexBefore, "Codex's settings weren't touched (it has a shell)")
      ctx.expectEqual(read(".cursor/mcp.json"), cursorBefore, "nor Cursor's")
      ctx.expectEqual((await dew("connect", "--dry-run")).json.flatMap { ($0 as? [String: Any])?["status"] as? String }, "unchanged", "again: nothing to do")

      // A plan that isn't the one shown isn't done.
      let stale = ["connect", "--mcp", "--yes", "--expect", "0000"]
      ctx.expectEqual((await dewArgs(stale)).status, 1, "a stale --expect")
      ctx.expect(link(".claude/skills/dew") != nil, "still linked")
      ctx.expectEqual(read(".codex/config.toml"), codexBefore, "nothing changed")

      let everywhere = await dew("connect", "--mcp", "--yes")
      ctx.expectEqual(everywhere.status, 0, "dew connect --mcp: \(everywhere.stderr)")
      let codex = read(".codex/config.toml") ?? ""
      ctx.expect(codex.hasPrefix(codexBefore ?? "?") && codex.contains("[mcp_servers.dew]\ncommand = \"\(tool.path)\""), "Codex: a table added after the rest", codex)
      let cursor = read(".cursor/mcp.json") ?? ""
      ctx.expect(cursor.contains("// servers I added") && cursor.contains("\"dew\": {"), "Cursor: its comment kept, dew added", cursor)

      let gone = await inTerminal(ctx, delegate, ["disconnect"], answer: "y")
      ctx.expectEqual(gone.status, 0, "dew disconnect, answered yes in a terminal: \(gone.output)")
      ctx.expect(gone.output.contains("Disconnecting Dew from") && gone.output.contains("skill removed from"), "it said what it took out", gone.output)
      ctx.expect(link(".claude/skills/dew") == nil && link(".agents/skills/dew") == nil, "the links are gone")
      ctx.expectEqual(read(".codex/config.toml"), codexBefore, "Codex's file is as it was")
      ctx.expectEqual(read(".cursor/mcp.json"), cursorBefore, "Cursor's too")
      ctx.expectEqual(read(".gemini/skills/other/SKILL.md"), "someone else's", "another skill stays")
    }

    s.test("dew cli: Connect all in Settings sets up outside agents after skipping setup",
           requires: [.shellDriver, .captures]) { [self] ctx in
      let (_, w) = try await ctx.shell()
      try await PixelScreen.moveToTwoX(w, ctx)
      if PixelScreen.wantsTwoX {
        w.setFrame(NSRect(x: w.frame.minX, y: w.frame.maxY - 870, width: 1280, height: 870), display: true)
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
      }
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("dew-e2e-\(UUID().uuidString)", isDirectory: true)
      let home = try fakeHome(ctx, in: scratch, agents: [".claude", ".codex", "Library/Application Support/Claude"])
      let on = app.preferences.allowCommandLineControl
      let full = app.preferences.agentsFullAccess
      let scheme = app.colorScheme
      ctx.onCleanup {
        app.colorScheme = scheme
        app.setBoolPreference(.agentsFullAccess, full)
        app.setBoolPreference(.allowCommandLineControl, on)
        env.modals.dismiss()
        try? FileManager.default.removeItem(at: scratch)
      }
      app.setBoolPreference(.allowCommandLineControl, false)
      app.setBoolPreference(.agentsFullAccess, false)
      try await AgentAccessE2E.open(ctx, env, in: w, waitingForAgents: false)
      @MainActor func press(_ name: String) async throws {
        let id = "preferences.button.agents.\(name)"
        let frame = try await ctx.visibleControl(id, in: w, name, scrollingIn: AgentAccessE2E.list)
        await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w)
      }
      @MainActor func capturePage(_ name: String) async throws {
        let list = try ctx.unwrap(E2EViewFrames.frame(AgentAccessE2E.list, in: w), "AI list")
        E2EInput.scroll(dy: -2000, at: NSPoint(x: list.midX, y: list.midY), in: w)
        for dark in [false, true] {
          app.colorScheme = dark ? .dark : .light
          await ctx.sleep(0.8)
          ctx.capture(w, "outside-agents-\(name)-\(dark ? "dark" : "light")")
        }
      }
      _ = try await ctx.visibleControl("preferences.button.agents.connect", in: w, "Connect all", scrollingIn: AgentAccessE2E.list)
      try await press("refresh")
      _ = try await ctx.visibleControl("preferences.button.agents.connect", in: w, "Connect all after refresh", scrollingIn: AgentAccessE2E.list)
      try await capturePage("setup")
      try await press("connect")
      try await ctx.waitUntil("all three connected", timeout: 8) {
        app.preferences.allowCommandLineControl && E2EViewFrames.frame("preferences.button.agents.disconnect", in: w) != nil
      }
      ctx.expect(E2EViewFrames.frame("preferences.sheet.close", in: w) == nil, "no follow-up sheet")
      ctx.expect(!app.preferences.agentsFullAccess, "Full access stays off")
      for path in [".local/bin/dew", ".claude/skills/dew/SKILL.md", ".agents/skills/dew/SKILL.md"] {
        ctx.expect(FileManager.default.fileExists(atPath: home.appendingPathComponent(path).path), "installed \(path)")
      }
      let desktop = home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
      ctx.expect(try String(contentsOf: desktop, encoding: .utf8).contains("mcpServers"), "Claude Desktop has MCP")
      try await capturePage("connected")
      let codex = home.appendingPathComponent(".codex/config.toml")
      for value in [true, false] {
        let toggle = try await ctx.visibleControl("preferences.toggle.connect.mcp", in: w, "MCP", scrollingIn: AgentAccessE2E.list)
        await E2EInput.click(at: NSPoint(x: toggle.midX, y: toggle.midY), in: w)
        try await ctx.waitUntil("Codex MCP \(value ? "enabled" : "disabled")", timeout: 4) {
          guard let file = try? String(contentsOf: codex, encoding: .utf8) else { return false }
          return file.contains("[mcp_servers.dew]") == value
        }
        ctx.expect(try String(contentsOf: desktop, encoding: .utf8).contains("\"dew\""), "Claude Desktop keeps MCP")
        if value { try await capturePage("mcp") }
      }
      try await press("pause")
      try await ctx.waitUntil("outside access paused", timeout: 4) { !app.preferences.allowCommandLineControl }
      ctx.expect(FileManager.default.fileExists(atPath: home.appendingPathComponent(".agents/skills/dew/SKILL.md").path), "skill stays installed")
      ctx.expect(try String(contentsOf: desktop, encoding: .utf8).contains("\"dew\""), "Desktop stays configured")
      let permissions = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.agentPermissions, "agent permissions")
      ctx.expect(permissions.gate.decide(["tabs"], isOn: false, asks: true) == .refuse(.off), "Pause silences requests")
      try await capturePage("paused")
      try await press("skill.claude")
      try await ctx.waitUntil("Claude disconnected while paused", timeout: 4) {
        E2EViewFrames.frame("preferences.button.agents.connect", in: w) != nil
      }
      try await press("connect")
      try await ctx.waitUntil("reconnected while paused", timeout: 4) {
        E2EViewFrames.frame("preferences.button.agents.disconnect", in: w) != nil
      }
      ctx.expect(!app.preferences.allowCommandLineControl && permissions.gate.paused, "only Resume restores access")
      try await press("pause")
      try await ctx.waitUntil("outside access resumed", timeout: 4) { app.preferences.allowCommandLineControl }
      ctx.expect(!permissions.gate.paused, "Resume clears the pause")
      try await press("disconnect")
      try await ctx.waitUntil("access disabled", timeout: 4) { !app.preferences.allowCommandLineControl }
      ctx.expect(FileManager.default.fileExists(atPath: home.appendingPathComponent(".local/bin/dew").path), "CLI remains")
      ctx.expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".agents/skills/dew").path), "shared skill removed")
      ctx.expect(!((try? String(contentsOf: desktop, encoding: .utf8)) ?? "").contains("\"dew\""), "MCP removed")
      try await press("skill.claude")
      try await ctx.waitUntil("one agent can connect", timeout: 4) { app.preferences.allowCommandLineControl }
      try await press("skill.claude")
      try await ctx.waitUntil("disconnecting the last agent stops access", timeout: 4) { !app.preferences.allowCommandLineControl }
    }

    s.test("dew cli: Settings connects and disconnects each agent or shared skill from the list",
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
        let frame = try await ctx.visibleControl("preferences.button.agents.\(id)", in: w, id, scrollingIn: AgentAccessE2E.list)
        await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w)
      }
      @MainActor func shot(_ name: String, last: String? = nil) async {
        await agentsGroupShot(ctx, w, name, last: last ?? "preferences.toggle.agentsFullAccess")
      }

      app.setBoolPreference(.allowCommandLineControl, true)
      env.modals.present(.accountPreferences(AgentAccessE2E.page))
      app.setBoolPreference(.agentsFullAccess, false)
      for id in ["skill.claude", "skill.agents", "mcp.claude-desktop"] {
        _ = try await ctx.visibleControl("preferences.button.agents.\(id)", in: w, id, scrollingIn: AgentAccessE2E.list)
      }
      for value in [true, false] {
        let toggle = try await ctx.visibleControl("preferences.toggle.agentsFullAccess", in: w, "Full access", scrollingIn: AgentAccessE2E.list)
        await E2EInput.click(at: NSPoint(x: toggle.midX, y: toggle.midY), in: w)
        try await ctx.waitUntil("Full access \(value ? "on" : "off")", timeout: 3) { app.preferences.agentsFullAccess == value }
      }
      _ = try await ctx.visibleControl("preferences.button.dewConnectInstall", in: w, "Install", scrollingIn: AgentAccessE2E.list)
      _ = try await ctx.visibleControl("preferences.toggle.connect.mcp", in: w, "MCP", scrollingIn: AgentAccessE2E.list)
      await shot("connect-1-nothing-connected")

      try await flip("skill.agents")
      try await ctx.waitUntil("the shared folder's link was made", timeout: 8) { link(".agents/skills/dew") != nil }
      ctx.expect(link(".claude/skills/dew") == nil, "and nothing else")
      try await flip("mcp.claude-desktop")
      try await ctx.waitUntil("Claude Desktop's entry was added", timeout: 8) { desktopHasDew() }
      await shot("connect-2-codex-group-and-claude-desktop")

      try await flip("skill.agents")
      try await ctx.waitUntil("the shared link went with its group", timeout: 8) { link(".agents/skills/dew") == nil }
      ctx.expect(desktopHasDew(), "Claude Desktop's stays")
      await shot("connect-3-shared-group-disconnected")

      // A settings file Dew can't read: its row says so and can't change; the others still work.
      try "{ oops".write(to: desktop, atomically: true, encoding: .utf8)
      try await flip("skill.claude")
      try await ctx.waitUntil("Claude Code's link was made", timeout: 8) { link(".claude/skills/dew") != nil }
      try await flip("mcp.claude-desktop")
      try await Task.sleep(nanoseconds: 800_000_000)
      ctx.expectEqual(try? String(contentsOf: desktop, encoding: .utf8), "{ oops", "the file Dew can't read wasn't touched")
      await shot("connect-4-unreadable-settings")

      try await flip("pause")
      try await ctx.waitUntil("access paused", timeout: 3) { !app.preferences.allowCommandLineControl }
      ctx.expect(link(".claude/skills/dew") != nil, "Claude Code is still connected")
      await shot("connect-5-paused")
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
      let replace = "preferences.button.dewSkillReplace.~/.claude/skills/dew"
      _ = try await ctx.visibleControl(replace, in: w, "the edited copy's Replace button", scrollingIn: AgentAccessE2E.list)
      for dark in [false, true] {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        await agentsGroupShot(ctx, w, "skill-copy-1-edited-\(dark ? "dark" : "light")")
      }
      NSApp.appearance = appearance
      let button = try await ctx.visibleControl(replace, in: w, "the edited copy's Replace button", scrollingIn: AgentAccessE2E.list)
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

  /// The outside agents group, scrolled to the bottom of the Settings page.
  @MainActor
  func agentsGroupShot(_ ctx: E2EContext, _ w: NSWindow, _ name: String, last: String? = nil) async {
    let last = last ?? "preferences.toggle.agentsFullAccess"
    let listID = AgentAccessE2E.list
    _ = try? await ctx.visibleControl(last, in: w, "the group's last row", scrollingIn: listID)
    if let list = E2EViewFrames.frame(listID, in: w) {
      E2EInput.scroll(dy: -2000, at: NSPoint(x: list.midX, y: list.midY), in: w)
    }
    try? await Task.sleep(nanoseconds: 600_000_000)
    guard let image = E2ECapture.windowImage(w), let content = w.contentView,
          let tabs = E2EViewFrames.frame("preferences.category.General", in: w),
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
