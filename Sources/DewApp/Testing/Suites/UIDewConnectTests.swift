import AppKit
import DewCore

/// `dew connect` and Settings › Advanced › "Connect your AI agents", on a made-up home folder with
/// every agent's folder in it: the person's own agents' settings are never touched by a run.
extension UISuites {
  func addDewConnectTests(_ s: E2ESuite) {
    // Without `dew mcp` (a build without the private repository, `DewExtras.hasPrivateFeatures`): skills only, and --mcp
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
      let mcp = DewExtras.hasPrivateFeatures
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

    s.test("dew cli: Settings' Connect your AI agents shows the agents found, connects them and disconnects them",
           requires: [.shellDriver, .captures]) { [self] ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("dew-e2e-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
      let home = try fakeHome(ctx, in: scratch, agents: [".claude", ".codex", "Library/Application Support/Claude"])
      let on = app.preferences.allowCommandLineControl
      ctx.onCleanup {
        app.setBoolPreference(.allowCommandLineControl, on)
        env.modals.dismiss()
        try? FileManager.default.removeItem(at: scratch)
      }
      app.setBoolPreference(.allowCommandLineControl, true)
      env.modals.present(.accountPreferences(.advanced))
      let open = try await ctx.visibleControl("preferences.button.dewConnect", in: w, "Connect… button", scrollingIn: "preferences.advanced.list")
      await E2EInput.click(at: NSPoint(x: open.midX, y: open.midY), in: w)
      _ = try await ctx.visibleControl("preferences.button.dewConnectApply", in: w, "the Connect button", scrollingIn: "preferences.advanced.list")
      // Claude Desktop's MCP server is the private repository's (`DewExtras.hasPrivateFeatures`).
      let mcp = DewExtras.hasPrivateFeatures
      for agent in ["claude-code", "codex"] + (mcp ? ["claude-desktop"] : []) {
        ctx.expect(E2EViewFrames.frame("preferences.toggle.connect.\(agent)", in: w) != nil, "a switch for \(agent)")
      }
      ctx.expect(E2EViewFrames.frame("preferences.toggle.connect.cursor", in: w) == nil, "none for an agent that isn't here")
      ctx.capture(w, "connect agents plan")

      let apply = try await ctx.visibleControl("preferences.button.dewConnectApply", in: w, "the Connect button", scrollingIn: "preferences.advanced.list")
      await E2EInput.click(at: NSPoint(x: apply.midX, y: apply.midY), in: w)
      let claude = home.appendingPathComponent(".claude/skills/dew")
      try await ctx.waitUntil("the skill was linked", timeout: 8) { (try? FileManager.default.destinationOfSymbolicLink(atPath: claude.path)) != nil }
      ctx.expect(FileManager.default.fileExists(atPath: home.appendingPathComponent(".agents/skills/dew/SKILL.md").path), "for Codex too")
      if mcp {
        let desktop = try? String(contentsOf: home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json"), encoding: .utf8)
        ctx.expect(desktop?.contains("\"dew\"") == true, "and the MCP server for Claude Desktop", desktop ?? "")
      }
      _ = try await ctx.visibleControl("preferences.button.dewDisconnect", in: w, "the Disconnect button", scrollingIn: "preferences.advanced.list")
      ctx.capture(w, "connect agents done")

      let disconnect = try await ctx.visibleControl("preferences.button.dewDisconnect", in: w, "the Disconnect button", scrollingIn: "preferences.advanced.list")
      await E2EInput.click(at: NSPoint(x: disconnect.midX, y: disconnect.midY), in: w)
      try await ctx.waitUntil("the skill link was taken out", timeout: 8) { (try? FileManager.default.destinationOfSymbolicLink(atPath: claude.path)) == nil }
      if mcp {
        let after = try? String(contentsOf: home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json"), encoding: .utf8)
        ctx.expect(after?.contains("\"dew\"") == false, "and Claude Desktop's entry", after ?? "")
      }
    }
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
