#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// `dew mcp` and `dew skill`, run as an MCP client and an agent run them: the tool in this app as a
/// stdio server against this run's profile, through the older handshake and the stateless revision, and the skill written
/// into a scratch project and home.
extension UISuites {
  func addDewMCPTests(_ s: E2ESuite) {
    s.test("dew cli: a dew mcp whose file a Dew update replaced is still asked about as what started it",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { [self] ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let permissions = try ctx.unwrap(delegate.agentPermissions, "agent permissions")
      let (_, scratch) = try await dewTool(ctx, delegate)
      let ws = await d.e2eCreateWorkspace(title: "Dew MCP after an update")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)

      // A client starts its server and keeps it (the Claude app starts its with itself, and keeps them for days); a Dew
      // update meanwhile replaces the app, and with it the file that server runs from. Here: a copy of the tool, deleted
      // once it runs, started by Dew itself.
      let copy = scratch.appendingPathComponent("bin/dew")
      try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
      try FileManager.default.copyItem(at: DewInstaller.tool(inApp: Bundle.main.bundleURL), to: copy)
      let client = try MCPTestClient(tool: copy, profile: delegate.options.resolvedUserDataDirectory.path, cwd: scratch)
      ctx.onCleanup { client.stop() }
      _ = try await client.call(ctx, "initialize", ["protocolVersion": "2025-06-18", "capabilities": [:] as [String: Any],
                                                    "clientInfo": ["name": "e2e", "version": "1"]])
      client.notify("notifications/initialized")
      let page = try ctx.fixture("/nav/a.html").absoluteString
      let opened = try await client.call(ctx, "tools/call", ["name": "open", "arguments": ["args": [page], "wait": true, "timeout": 15, "json": true]])
      let id = try ctx.unwrap((try? JSONSerialization.jsonObject(with: Data(MCPTestClient.text(opened).utf8)) as? [String: Any])?["id"] as? String,
                              "the new page's id")
      try FileManager.default.removeItem(at: copy)

      let asked = permissions.asks, attention = permissions.drawsAttention
      permissions.asks = true
      permissions.drawsAttention = false
      ctx.onCleanup {
        for question in permissions.questions { permissions.dismissed(question) }
        permissions.asks = asked
        permissions.drawsAttention = attention
        // The Don't allows below.
        permissions.store.removeAll(agentKey: UISuites.ownAppKey())
        permissions.store.removeAll(agentKey: "claude@Q6L2SF6YDW")
      }
      @MainActor func question(_ what: String, _ matches: @escaping @MainActor (AgentQuestion) -> Bool) async throws -> AgentQuestion {
        try await ctx.waitUntil("Dew asks (\(what))", timeout: 15) {
          permissions.questions.contains(where: matches) && E2EViewFrames.frame("promptModal.button.Don't allow", in: w) != nil
        }
        await ctx.sleep(0.5)
        return try ctx.unwrap(permissions.questions.first(where: matches), "the open question")
      }

      // The server reads the page: Dew asks, about what started it (Dew itself here), with answers that can last.
      let reading = Task { @MainActor in
        ((try? await client.request(ctx, "tools/call", ["name": "text", "arguments": ["tab": id]]))?["result"] as? [String: Any])?["isError"] as? Bool
      }
      let asking = try await question("the server") { _ in true }
      ctx.capture(w, "dew mcp after an update asks")
      ctx.expect(asking.agent.key != "unknown" && asking.agent.name != AgentIdentity.unknownProgramName,
                 "named as what started it, not as an unknown program", "\(asking.agent.name) (\(asking.agent.key))")
      ctx.expectEqual(asking.agent.key, UISuites.ownAppKey(), "the app that started the server")
      ctx.expectEqual(asking.agent.sessionKind, .started, "its session is the server it started")
      ctx.expect(asking.allowsLastingAnswers, "so Always is offered")
      permissions.answer(asking, .deny)
      ctx.expectEqual(await reading.value, true, "Don't allow: the read is refused")

      // The Claude app's own server, as the walk sees it after an update: dew (its file gone) ← the app's
      // disclaimer helper ← Claude, signed by Anthropic. The tree is made up (the Claude app isn't on test Macs); the
      // question and its card are Dew's.
      let claude = AgentIdentity.resolve(peer: 900, in: ClaudeAppServerTree())
      ctx.expectEqual(claude.name, "Claude", "the Claude app, by name")
      let claudeAsking = Task { @MainActor in
        await permissions.access(for: claude, site: asking.site) { _ in } == .denied
      }
      let claudeQuestion = try await question("the Claude app") { $0.agent.key == claude.key }
      ctx.capture(w, "the claude app's dew mcp after an update asks")
      ctx.expect(claudeQuestion.allowsLastingAnswers && claudeQuestion.allowsEverySite, "Always, on this site or every site, is offered")
      permissions.answer(claudeQuestion, .deny)
      ctx.expectEqual(await claudeAsking.value, true, "Don't allow")
    }

    s.test("dew cli: dew mcp offers the app's commands as tools and runs them over the socket",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { [self] ctx in
      let (d, _) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let (dewArgs, scratch) = try await dewTool(ctx, delegate)
      let ws = await d.e2eCreateWorkspace(title: "Dew MCP")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)

      let client = try MCPTestClient(tool: DewInstaller.tool(inApp: Bundle.main.bundleURL),
                                     profile: delegate.options.resolvedUserDataDirectory.path, cwd: scratch)
      ctx.onCleanup { client.stop() }

      // The handshake most clients still use.
      let hello = try await client.call(ctx, "initialize", ["protocolVersion": "2025-06-18", "capabilities": [:] as [String: Any],
                                                             "clientInfo": ["name": "e2e", "version": "1"]])
      ctx.expectEqual(hello["protocolVersion"] as? String, "2025-06-18", "it speaks the client's version")
      ctx.expectEqual((hello["serverInfo"] as? [String: Any])?["name"] as? String, "dew", "it's dew")
      client.notify("notifications/initialized")
      let tools = try await client.call(ctx, "tools/list")["tools"] as? [[String: Any]] ?? []
      let names = tools.compactMap { $0["name"] as? String }
      let expected = DewCommands.commands.map(\.name).filter { !DewCommands.notAgentTools.contains($0) }
      ctx.expectEqual(names, expected, "every command but the person's own is a tool, from the app's own list")
      let click = tools.first { $0["name"] as? String == "click" }
      let clickProperties = (click?["inputSchema"] as? [String: Any])?["properties"] as? [String: Any]
      ctx.expect(clickProperties?["wait"] != nil && clickProperties?["args"] != nil, "click's options came from its usage line", "\(clickProperties ?? [:])")

      let page = try ctx.fixture("/nav/a.html").absoluteString
      let opened = try await client.call(ctx, "tools/call", ["name": "open", "arguments": ["args": [page], "wait": true, "timeout": 15, "json": true]])
      ctx.expect(opened["isError"] as? Bool == false, "open", MCPTestClient.text(opened))
      let id = try ctx.unwrap((try? JSONSerialization.jsonObject(with: Data(MCPTestClient.text(opened).utf8)) as? [String: Any])?["id"] as? String,
                              "the new page's id")
      ctx.expectEqual(app.tab(UUID(uuidString: id)!)?.workspaceID?.uuidString, ws, "it opened in the workspace in front")
      let read = try await client.call(ctx, "tools/call", ["name": "text", "arguments": ["tab": id]])
      ctx.expect(MCPTestClient.text(read).contains("Nav A"), "text reads the page", MCPTestClient.text(read))
      let cut = try await client.call(ctx, "tools/call", ["name": "html", "arguments": ["tab": id, "max_chars": 50]])
      // The app cuts it (--max-chars) and says where to read on (--offset).
      ctx.expect(MCPTestClient.text(cut).contains("truncated") && MCPTestClient.text(cut).contains("--offset"), "a long answer is cut where the app says",
                 MCPTestClient.text(cut))
      let next = try await client.call(ctx, "tools/call", ["name": "html", "arguments": ["tab": id, "max_chars": 50, "offset": 50]])
      ctx.expectEqual(next["isError"] as? Bool, false, "and offset reads on: \(MCPTestClient.text(next))")

      let shot = try await client.call(ctx, "tools/call", ["name": "screenshot", "arguments": [:] as [String: Any]])
      let content = shot["content"] as? [[String: Any]] ?? []
      ctx.expectEqual(content.first?["type"] as? String, "image", "a screenshot comes back as a picture")
      ctx.expect((content.first?["data"] as? String).flatMap { Data(base64Encoded: $0) }.flatMap(NSImage.init(data:)) != nil, "one that reads")

      let failed = try await client.call(ctx, "tools/call", ["name": "click", "arguments": ["args": ["#nothing-here"], "tab": id]])
      ctx.expectEqual(failed["isError"] as? Bool, true, "a failed command is a tool error")
      ctx.expect(MCPTestClient.text(failed).contains("dew click:") && MCPTestClient.text(failed).contains("(exit 1: failed"),
                 "with the app's message and what its status means", MCPTestClient.text(failed))
      let hints = app.preferences.reduceHints
      let refused = try await client.call(ctx, "tools/call", ["name": "settings", "arguments": ["args": ["set", "reduce-hints", hints ? "off" : "on"]]])
      ctx.expect(refused["isError"] as? Bool == true && MCPTestClient.text(refused).contains("Full access"),
                 "settings set waits for Full access", MCPTestClient.text(refused))
      ctx.expectEqual(app.preferences.reduceHints, hints, "and the setting stayed")

      // The app holds an agent's calls to the same, whatever the way in: a setting's command, a file to write.
      let linksOnHover = app.preferences.bool(.showLinksOnHover)
      let toggling = try await client.call(ctx, "tools/call", ["name": "run", "arguments": ["args": ["settings.toggleShowLinksOnHover"]]])
      ctx.expect(toggling["isError"] as? Bool == true && MCPTestClient.text(toggling).contains("Full access"),
                 "dew run of a setting's command waits for Full access", MCPTestClient.text(toggling))
      ctx.expectEqual(app.preferences.bool(.showLinksOnHover), linksOnHover, "and the setting stayed")
      for args in [[], ["state"]] {
        let reading = try await client.call(ctx, "tools/call", ["name": "ui", "arguments": ["args": args]])
        ctx.expectEqual(reading["isError"] as? Bool, false, "reading its state is fine (ui \(args.joined()))")
      }
      // A file to write isn't the agent's to name: not offered as an option, and held by the app inside a batch too.
      for step in [["console", "-o", "/tmp/dew-agent-log.txt", "--tab", id]] {
        let held = try await client.call(ctx, "tools/call", ["name": "batch", "arguments": ["steps": [step]]])
        ctx.expect(held["isError"] as? Bool == true, "dew \(step[0]) \(step[1]) through a batch is refused", MCPTestClient.text(held))
      }
      ctx.expect(!FileManager.default.fileExists(atPath: "/tmp/dew-agent-log.txt"), "and nothing was written")
      let pasting = try await client.call(ctx, "tools/call", ["name": "key", "arguments": ["args": ["cmd+v"], "tab": id]])
      ctx.expect(pasting["isError"] as? Bool == true && MCPTestClient.text(pasting).contains("clipboard"),
                 "pasting the person's clipboard into a page is refused", MCPTestClient.text(pasting))

      // A page asking for the microphone: an agent can turn it down, never allow it. A page's own confirm it can answer.
      let mic = MockMediaCaptureRequest(origin: URL(string: "https://meet.example"), kinds: [.microphone], site: URL(string: "https://meet.example"))
      app.modals.present(.mediaCapture(mic, tabTitle: "Meet", isPrivate: false))
      ctx.onCleanup { while app.cards.top != nil { app.cards.topList.dismiss() } }
      let allowing = try await client.call(ctx, "tools/call", ["name": "dialog", "arguments": ["args": ["accept"]]])
      ctx.expect(allowing["isError"] as? Bool == true && MCPTestClient.text(allowing).contains("only the person"),
                 "dew dialog accept on a microphone request is the person's", MCPTestClient.text(allowing))
      ctx.expect(mic.allowed == nil, "the microphone wasn't allowed")
      ctx.expect(app.cards.top != nil, "and the question is still there for the person")
      let declining = try await client.call(ctx, "tools/call", ["name": "dialog", "arguments": ["args": ["dismiss"]]])
      ctx.expectEqual(declining["isError"] as? Bool, false, "turning it down is fine")
      ctx.expect(mic.allowed?.isEmpty ?? true, "and nothing was allowed")
      // A certificate warning (the page's state, as an engine's deny leaves it): going past it is the person's.
      let warned = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: id)!), "the page")
      let before = warned.liveState.loadState
      warned.liveState.loadState = .loaded(LoadError(code: -202, description: "ERR_CERT_AUTHORITY_INVALID",
                                                     failedURL: URL(string: "https://self-signed.badssl.com/")))
      let continuing = try await client.call(ctx, "tools/call", ["name": "dialog", "arguments": ["args": ["accept", "--tab", id]]])
      warned.liveState.loadState = before
      ctx.expect(continuing["isError"] as? Bool == true && MCPTestClient.text(continuing).contains("Full access"),
                 "dew dialog accept on a certificate warning waits for Full access", MCPTestClient.text(continuing))
      _ = try await client.call(ctx, "tools/call", ["name": "js", "arguments": ["args": ["setTimeout(() => window.__answer = confirm('Go on?'), 50); 1"], "tab": id]])
      try await ctx.waitUntil("the page asks", timeout: 5) { app.cards.top != nil }
      let confirming = try await client.call(ctx, "tools/call", ["name": "dialog", "arguments": ["args": ["accept"]]])
      ctx.expectEqual(confirming["isError"] as? Bool, false, "a page's own confirm an agent may answer")
      try await ctx.waitUntil("the page got its answer", timeout: 5) {
        MCPTestClient.text(try await client.call(ctx, "tools/call", ["name": "js", "arguments": ["args": ["window.__answer"], "tab": id]])) == "true"
      }
      let notes = scratch.appendingPathComponent("notes.txt")
      try "the person's notes".write(to: notes, atomically: true, encoding: .utf8)
      // Files on the Mac are the agent's own to open: a file page isn't read through dew, nor opened through dew mcp.
      let filePage = try ctx.unwrap(app.createTab(url: notes, options: TabOpenOptions(switchToTab: false)), "a file page of the person's")
      ctx.onCleanup { if app.tab(filePage) != nil { app.closeTab(filePage, source: .app, stackUndo: false, userInitiated: false, canUndo: false) } }
      let readingFile = try await client.call(ctx, "tools/call", ["name": "text", "arguments": ["tab": filePage.uuidString]])
      ctx.expect(readingFile["isError"] as? Bool == true && MCPTestClient.text(readingFile).contains("files on this Mac"),
                 "a file page isn't read through dew", MCPTestClient.text(readingFile))
      // Other apps' links: not opened through dew mcp, nor a page's request to open one answered (an agent's shell has `open`).
      for link in ["vscode://file/tmp/x", notes.absoluteString] {
        let opening = try await client.call(ctx, "tools/call", ["name": "open", "arguments": ["args": [link]]])
        ctx.expect(opening["isError"] as? Bool == true, "dew mcp doesn't open \(link)", MCPTestClient.text(opening))
      }
      app.modals.present(.externalProtocol(StandInProtocol()))
      let openingApp = try await client.call(ctx, "tools/call", ["name": "dialog", "arguments": ["args": ["accept"]]])
      ctx.expect(openingApp["isError"] as? Bool == true && MCPTestClient.text(openingApp).contains("another app"),
                 "a page's request to open another app isn't answered through dew mcp", MCPTestClient.text(openingApp))
      _ = try await client.call(ctx, "tools/call", ["name": "dialog", "arguments": ["args": ["dismiss"]]])
      // Imports, Extensions from folders and extension management are the person's.
      for command in ["importExtensions", "openUnpackedExtensions"] {
        let running = try await client.call(ctx, "tools/call", ["name": "run", "arguments": ["args": [command]]])
        ctx.expect(running["isError"] as? Bool == true && MCPTestClient.text(running).contains("only the person"),
                   "\(command) is the person's", MCPTestClient.text(running))
      }
      // The command bar holds an agent's pick as `dew run` does: typed and picked, an import isn't run.
      let opening = try await client.call(ctx, "tools/call", ["name": "run", "arguments": ["args": ["lazySearch"]]])
      ctx.expect(opening["isError"] as? Bool == false, "the command bar opens for an agent", MCPTestClient.text(opening))
      try await ctx.waitUntil("the command bar", timeout: 3) { app.commandSystem?.currentLazySearchModel != nil }
      _ = try await client.call(ctx, "tools/call", ["name": "ui", "arguments": ["args": ["type", "Import extensions"]]])
      // Its row highlighted, then picked as Return or a click picks it (`LazySearchModel.choose`), under an outside agent's
      // input. (In a background run the field's ⏎ sees the row count from before the typing, so it isn't sent as a key.)
      @MainActor func importRow() -> Int? {
        app.commandSystem?.currentLazySearchModel?.flatOptions.firstIndex {
          if case .command(let id) = $0.action { return id == .importExtensions }
          return false
        }
      }
      try await ctx.waitUntil("Import extensions' row", timeout: 8) { importRow() != nil }
      let lastBefore = app.commandSystem?.env.lastExecutedCommandID
      let row = try ctx.unwrap(importRow(), "the row")
      let pickedRow = app.commandSystem?.currentLazySearchModel.map { model in
        model.flatOptions[safe: row].map { "\($0.action) disabled=\($0.disabled) index=\(row)/\(model.flatOptions.count)" }
      } ?? nil
      AgentInput.refused = nil
      await AgentInput.during(outsideAgent: true) { app.commandSystem?.currentLazySearchModel?.choose(at: row) }
      let refusal = AgentInput.refused
      AgentInput.refused = nil
      try? await Task.sleep(for: .milliseconds(300))
      let ran = app.commandSystem?.env.lastExecutedCommandID
      let shown = app.commandSystem?.env.modals.modal.map { "\($0)" } ?? "none"
      ctx.expect(refusal?.contains("only the person") == true && ran == lastBefore, "an import picked in the command bar isn't run",
                 "\(refusal ?? "no refusal") | ran \(ran?.rawValue ?? "-") | modal \(shown) | row \(pickedRow ?? "none")")
      ctx.expect(!shown.contains("syncBrowser"), "and nothing to import opened", shown)
      if shown.contains("syncBrowser") { app.commandSystem?.env.modals.dismiss() }
      if app.commandSystem?.currentLazySearchModel != nil { _ = try await client.call(ctx, "tools/call", ["name": "ui", "arguments": ["args": ["key", "escape"]]]) }
      // An extension's install is the person's to accept, Full access or not: not by dew dialog, nor by Return on the prompt.
      if let extensions = app.commandSystem?.extensions, let deliver = extensions.controller.onInstallRequest {
        let install = FakeExtensionInstallRequest(name: "E2E Agent Install")
        deliver(install)
        try await ctx.waitUntil("Dew's install prompt", timeout: 3) { extensions.pendingInstall != nil }
        let dialogAccept = try await client.call(ctx, "tools/call", ["name": "dialog", "arguments": ["args": ["accept"]]])
        ctx.expect(install.answers.isEmpty, "dew dialog accept doesn't install it", MCPTestClient.text(dialogAccept))
        // Its Add button or Return (`answerInstall`) under an outside agent's input installs nothing.
        AgentInput.refused = nil
        await AgentInput.during(outsideAgent: true) { extensions.answerInstall(.everywhere) }
        let installRefusal = AgentInput.refused
        AgentInput.refused = nil
        ctx.expect(install.answers.isEmpty && installRefusal?.contains("only the person adds an extension") == true,
                   "an agent's Add on the prompt installs nothing", installRefusal ?? "no refusal")
        ctx.expect(extensions.pendingInstall != nil, "the prompt waits for the person")
        app.commandSystem?.env.modals.dismiss()
        try await ctx.waitUntil("the prompt answered no as it closed", timeout: 3) { install.answers == [false] }
        // An update's new permissions are the same step: an agent's Allow and turn on accepts nothing, the prompt stays.
        let updated = "e2efakeupdatedextension"
        app.commandSystem?.env.modals.present(.extensionPermissionsPrompt(extensionID: updated))
        AgentInput.refused = nil
        await AgentInput.during(outsideAgent: true) { extensions.answerNewPermissions(updated, allow: true) }
        let permissionsRefusal = AgentInput.refused
        AgentInput.refused = nil
        ctx.expect(permissionsRefusal?.contains("only the person gives an extension more access") == true,
                   "an agent's Allow on new permissions is refused", permissionsRefusal ?? "no refusal")
        ctx.expect(app.commandSystem?.env.modals.modal == .extensionPermissionsPrompt(extensionID: updated), "the prompt waits for the person")
        app.commandSystem?.env.modals.dismiss()
      } else {
        try ctx.fail("no extensions system to deliver an install request to")
      }
      let managing = try await client.call(ctx, "tools/call", ["name": "open", "arguments": ["args": ["dew://extensions"]]])
      ctx.expect(managing["isError"] as? Bool == true && MCPTestClient.text(managing).contains("extension management"),
                 "dew://extensions isn't opened through dew mcp", MCPTestClient.text(managing))
      let into = try await client.call(ctx, "tools/call", ["name": "screenshot", "arguments": ["args": [notes.path]]])
      ctx.expectEqual(into["isError"] as? Bool, true, "an agent's screenshot names no file")
      let history = try await client.call(ctx, "tools/call", ["name": "history", "arguments": [:] as [String: Any]])
      ctx.expectEqual(history["isError"] as? Bool, false, "history is a tool, as it is from a shell")
      let quitting = try await client.request(ctx, "tools/call", ["name": "quit", "arguments": [:] as [String: Any]])
      ctx.expectEqual((quitting["error"] as? [String: Any])?["code"] as? Int, -32602, "quit isn't a tool")
      // From a shell, a file that's there and isn't a picture isn't replaced either.
      ctx.expectEqual(await dewArgs(["screenshot", notes.path]).status, 1, "dew screenshot onto a text file is refused")
      ctx.expectEqual(try? String(contentsOf: notes, encoding: .utf8), "the person's notes", "and the file is as it was")

      // The stateless revision: no handshake, the version in each request.
      let meta: [String: Any] = ["io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": [:] as [String: Any]]
      let discovered = try await client.call(ctx, "server/discover", ["_meta": meta])
      ctx.expectEqual(discovered["resultType"] as? String, "complete", "server/discover")
      ctx.expect((discovered["supportedVersions"] as? [String])?.first == "2026-07-28", "it says what it speaks", "\(discovered)")
      let listed = try await client.call(ctx, "tools/list", ["_meta": meta])
      ctx.expectEqual((listed["tools"] as? [Any])?.count, tools.count, "the same tools, stateless")
      let title = try await client.call(ctx, "tools/call", ["_meta": meta, "name": "js", "arguments": ["args": ["document.title"], "tab": id]])
      ctx.expectEqual(MCPTestClient.text(title), "Nav A", "a stateless call")
      let tooOld = try await client.request(ctx, "tools/list", ["_meta": ["io.modelcontextprotocol/protocolVersion": "1900-01-01",
                                                                          "io.modelcontextprotocol/clientCapabilities": [:] as [String: Any]]])
      ctx.expectEqual((tooOld["error"] as? [String: Any])?["code"] as? Int, -32022, "a version it doesn't speak is refused")
      let status = await client.finish()
      ctx.expectEqual(status, 0, "it stops when the client closes its input")
    }

    s.test("dew cli: dew skill installs the app's skill for Claude Code and Codex, and leaves another one alone",
           requires: [.shellDriver]) { [self] ctx in
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let (dewArgs, scratch) = try await dewTool(ctx, delegate)
      @MainActor func dew(_ args: String...) async -> DewResult { await dewArgs(args) }
      let home = scratch.appendingPathComponent("home", isDirectory: true)
      try FileManager.default.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
      DewCommands.skillHomeOverride = home
      ctx.onCleanup { DewCommands.skillHomeOverride = nil }

      let printed = await dew("skill")
      ctx.expect(printed.status == 0, "dew skill", printed.stderr)
      let skill = try ctx.unwrap((printed.json as? [String: Any])?["skill"] as? String, "dew skill prints it")
      ctx.expect(skill.hasPrefix("---\nname: dew\n") && skill.contains(DewAgentGuide.marker), "a skill with Dew's mark", String(skill.prefix(200)))
      for command in DewCommands.commands where !DewCommands.notAgentTools.contains(command.name) {
        ctx.expect(skill.contains("- `dew \(command.usage)`"), "it lists dew \(command.name)")
      }

      let installed = await dew("skill", "install")
      ctx.expect(installed.status == 0, "dew skill install", installed.stderr)
      let codex = home.appendingPathComponent(".agents/skills/dew/SKILL.md")
      ctx.expectEqual(try? String(contentsOf: codex, encoding: .utf8), skill, "for Codex, which this home has")
      ctx.expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude").path), "and not for Claude Code, which it hasn't")
      ctx.expectEqual(await dew("skill", "install", "codex").status, 0, "again: already up to date")

      // The project's own: the repository's root, from a folder inside it.
      let repo = scratch.appendingPathComponent("repo", isDirectory: true)
      try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
      let claudeSkill = repo.appendingPathComponent(".claude/skills/dew/SKILL.md")
      try FileManager.default.createDirectory(at: claudeSkill.deletingLastPathComponent(), withIntermediateDirectories: true)
      try "a dew skill of the project's own".write(to: claudeSkill, atomically: true, encoding: .utf8)
      try FileManager.default.createDirectory(at: repo.appendingPathComponent("src"), withIntermediateDirectories: true)
      let (inside, _) = try await dewTool(ctx, delegate, cwd: repo.appendingPathComponent("src"))
      let fromInside = await inside(["skill", "install", "claude", "--project"])
      ctx.expect(fromInside.status == 1, "a skill that isn't Dew's is left alone", fromInside.stderr)
      ctx.expect(fromInside.stderr.contains("--force"), "and it says how to replace it", fromInside.stderr)
      ctx.expectEqual(try? String(contentsOf: claudeSkill, encoding: .utf8), "a dew skill of the project's own", "untouched")
      ctx.expectEqual(await inside(["skill", "install", "claude", "--project", "--force"]).status, 0, "--force")
      ctx.expectEqual(try? String(contentsOf: claudeSkill, encoding: .utf8), skill, "replaced")

      let snippet = await dew("skill", "agents-md")
      ctx.expect(((snippet.json as? [String: Any])?["text"] as? String)?.hasPrefix("## Browser: Dew") == true, "dew skill agents-md", snippet.stderr)
    }
  }
}

/// `dew mcp` as a client runs it: JSON-RPC lines in on stdin, answers out on stdout.
final class MCPTestClient: @unchecked Sendable {
  private let process = Process()
  private let input = Pipe()
  private let output = Pipe()
  private let lock = NSLock()
  private var buffer = Data()
  private var answers: [Int: [String: Any]] = [:]
  private var nextID = 1

  init(tool: URL, profile: String, cwd: URL) throws {
    process.executableURL = tool
    process.arguments = ["--profile", profile, "--no-launch", "mcp"]
    process.currentDirectoryURL = cwd
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    output.fileHandleForReading.readabilityHandler = { [weak self] handle in self?.received(handle.availableData) }
    try process.run()
  }

  private func received(_ data: Data) {
    lock.lock(); defer { lock.unlock() }
    buffer.append(data)
    while let newline = buffer.firstIndex(of: 0x0A) {
      let line = buffer[buffer.startIndex..<newline]
      buffer.removeSubrange(buffer.startIndex...newline)
      if let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let id = message["id"] as? Int { answers[id] = message }
    }
  }

  private func send(_ message: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
    input.fileHandleForWriting.write(data + Data([0x0A]))
  }

  func notify(_ method: String) { send(["jsonrpc": "2.0", "method": method]) }

  /// The whole answer to a request.
  @MainActor func request(_ ctx: E2EContext, _ method: String, _ params: [String: Any] = [:]) async throws -> [String: Any] {
    let id = takeID()
    send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
    try await ctx.waitUntil("dew mcp answers \(method)", timeout: 30) { self.answer(id) != nil }
    return answer(id) ?? [:]
  }

  private func takeID() -> Int {
    lock.lock(); defer { lock.unlock() }
    nextID += 1
    return nextID - 1
  }

  private func answer(_ id: Int) -> [String: Any]? {
    lock.lock(); defer { lock.unlock() }
    return answers[id]
  }

  /// A request's result (a protocol error fails the test).
  @MainActor func call(_ ctx: E2EContext, _ method: String, _ params: [String: Any] = [:]) async throws -> [String: Any] {
    let answer = try await request(ctx, method, params)
    ctx.expect(answer["result"] != nil, "a result for \(method)", "\(answer)")
    return try ctx.unwrap(answer["result"] as? [String: Any], "a result for \(method)")
  }

  static func text(_ result: [String: Any]) -> String {
    ((result["content"] as? [[String: Any]]) ?? []).compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
  }

  /// Closes its input and waits for it to stop: its exit status.
  func finish() async -> Int32 {
    try? input.fileHandleForWriting.close()
    for _ in 0..<50 where process.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
    return process.isRunning ? -1 : process.terminationStatus
  }

  func stop() {
    output.fileHandleForReading.readabilityHandler = nil
    if process.isRunning { process.terminate() }
  }
}

/// The Claude app running Dew's MCP server, after a Dew update replaced the file that server runs from: `dew mcp` (no
/// path, its kernel name dew) ← `Contents/Helpers/disclaimer` ← Claude, both signed by Anthropic as the app ships.
private struct ClaudeAppServerTree: ProcessTable {
  static let app = ProcessRecord.AppBundle(path: "/Applications/Claude.app", identifier: "com.anthropic.claudefordesktop", name: "Claude")
  let records: [Int32: ProcessRecord] = [
    900: ProcessRecord(pid: 900, parent: 720, path: "", arguments: ["/Applications/Dew.app/Contents/Helpers/dew", "mcp"], started: 9000,
                       kernelName: "dew"),
    720: ProcessRecord(pid: 720, parent: 700, path: "/Applications/Claude.app/Contents/Helpers/disclaimer", started: 7200),
    700: ProcessRecord(pid: 700, parent: 1, path: "/Applications/Claude.app/Contents/MacOS/Claude", started: 7000, app: app),
  ]
  func process(_ pid: Int32) -> ProcessRecord? { records[pid] }
  func signer(ofProcess pid: Int32, started: TimeInterval) -> CodeSigner {
    switch pid {
    case 700: .developer(team: "Q6L2SF6YDW", identifier: "com.anthropic.claudefordesktop", name: "Anthropic PBC")
    case 720: .developer(team: "Q6L2SF6YDW", identifier: "disclaimer", name: "Anthropic PBC")
    default: .unverified
    }
  }
}
