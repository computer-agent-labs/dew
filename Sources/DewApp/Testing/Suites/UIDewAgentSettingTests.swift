#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// What a run in the background gives back (a `Task`'s value must be Sendable).
private struct Ran: Sendable { var status: Int32; var stderr: String }

/// With Full access off, `dew settings set` from an agent Dew can name is put to the person ("Claude Code wants to change
/// a setting", `AgentPermissions.askToChange`): Change sets that one thing once, and anything else changes nothing. Only
/// the person answers it, one card shows at a time, and a caller Dew can't name is refused without one.
extension UISuites {
  func addDewAgentSettingTests(_ s: E2ESuite) {
    s.test("dew cli: with Full access off, an agent's change to a setting asks the person (Change, Dont, closed, no answer; no dew command answers it)",
           timeout: 240, requires: [.shellDriver]) { [self] ctx in
      let (_, w) = try await ctx.shell()
      let (delegate, app, permissions) = try askingAboutSettings(ctx)
      let commands = DewCommands(appDelegate: delegate)
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      @MainActor func agent(_ name: String, kind: AgentIdentity.Kind = .agent, session: AgentIdentity.SessionKind = .own) -> AgentIdentity {
        AgentIdentity(name: name, key: "cmd:\(name.lowercased().replacingOccurrences(of: " ", with: "-"))@E2ETEST001", kind: kind,
                      session: Self.thisProcess(), sessionKind: session,
                      signer: .developer(team: "E2ETEST001", identifier: "e2e", name: "Example"))
      }
      @MainActor func run(_ who: AgentIdentity, _ args: String..., mcp: Bool = false) -> Task<Ran, Never> {
        Task { @MainActor in
          let result = await dewAs(who, commands, args, client: mcp ? DewRequest.agentToolClient : nil)
          return Ran(status: result.status, stderr: result.stderr)
        }
      }
      @MainActor func question(_ what: String) async throws -> AgentSettingQuestion { try await settingQuestion(ctx, permissions, in: w, what) }
      var hints: Bool { app.preferences.reduceHints }
      let before = hints
      let other = before ? "off" : "on"
      let claude = agent("Claude Code"), codex = agent("Codex")

      // 1. It asks: who, which setting, and what it is and would be.
      let first = run(claude, "settings", "set", "reduce-hints", other)
      let asking = try await question("Claude Code's change")
      ctx.expectEqual(asking.agent.key, claude.key, "about the caller")
      ctx.expectEqual(AgentSettingModalView.text(asking.proposal),
                      "**General › Reduce informational hints**\n\(before ? "On → Off" : "Off → On")", "the setting, old and new")
      let card = ModalPresenter.Modal.agentSetting(asking)
      let words = "\(CornerPageCopy.title(card)) / \(CornerPageCopy.text(card, app: app) ?? "")"
      ctx.expect(words.contains("Claude Code") && words.contains("ants to change a setting"), "the card says who asks, and for what", words)
      ctx.expectEqual(Self.settingCards(app), 1, "one card")
      ctx.expectEqual(hints, before, "nothing changed yet")

      // No dew command answers it, the asker's or another's, a shell's or `dew mcp`'s; nor does a click made for one.
      await AgentDialogE2E.pastCornerGuard(ctx)
      ctx.capture(w, "agent setting question")
      // The card centered over the window (`AgentDialogs.setting`), drawn for the same ask: Claude Code signed by another
      // team, so Dew can't confirm it, and it has the plain terminal symbol as the other agent cards, never its own mark.
      ctx.expect(claude.isUnverifiedAgent, "Dew can't confirm this Claude Code")
      do {
        let content = try ctx.unwrap(w.contentView, "the window's content")
        let scheme = app.preferences.colorScheme
        let centered = AgentDialogs.setting(app: app, question: asking) { _ in }
        let width = AgentDialogCard.width, height = centered.height(width: AgentDialogCard.width)
        centered.frame = CGRect(x: (content.bounds.width - width) / 2, y: (content.bounds.height - height) / 2, width: width, height: height)
        content.addSubview(centered)
        app.colorScheme = .light
        await ctx.sleep(1.2)
        content.layoutSubtreeIfNeeded()
        ctx.capture(w, "agent setting question centered unconfirmed light")
        centered.removeFromSuperview()
        app.colorScheme = scheme
      }
      let button = try ctx.unwrap(E2EViewFrames.frame("promptModal.button.\(AgentSettingModalView.change)", in: w), "the Change button")
      let at = "\(Int(button.midX)),\(Int(w.frame.height - button.midY))"
      for who in [claude, codex] {
        for mcp in [false, true] {
          for args in [["ui", "click", at], ["ui", "press", at], ["ui", "key", "return"], ["ui", "type", "y"], ["press", "return"], ["press", "cmd+return"],
                       ["dialog", "accept"], ["dialog", "dismiss"]] {
            let tried = await dewAs(who, commands, args, client: mcp ? DewRequest.agentToolClient : nil)
            ctx.expect(tried.status != 0, "\(who.name): dew \(args.joined(separator: " "))\(mcp ? " through dew mcp" : "") is refused", tried.stderr)
          }
        }
      }
      await AgentInput.during(outsideAgent: true) { await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: w) }
      ctx.expect(permissions.settingQuestion === asking && Self.settingCards(app) == 1, "the card is still up, unanswered")
      ctx.expectEqual(hints, before, "and nothing changed")

      // Another agent's change meanwhile isn't asked: one card at a time.
      let meanwhile = await run(codex, "settings", "set", "theme", "dark").value
      ctx.expectEqual(meanwhile.status, DewCommands.unansweredCode, "a second change waits its turn (\(meanwhile.stderr))")
      ctx.expect(meanwhile.stderr.contains("already asking"), "saying why", meanwhile.stderr)
      ctx.expectEqual(Self.settingCards(app), 1, "still one card")

      try await AgentDialogE2E.answer(ctx, AgentSettingModalView.change, in: w)
      let changed = await first.value
      ctx.expectEqual(changed.status, 0, "Change: the command goes ahead (\(changed.stderr))")
      ctx.expectEqual(hints, !before, "and the setting changed")
      ctx.expect(!permissions.hasOpenQuestion && Self.settingCards(app) == 0, "the card went")
      ctx.expect(!app.preferences.agentsFullAccess, "Full access stays off")

      // What it is already needs no answer. The yes was for once: changing it back asks again, and Don't changes nothing.
      ctx.expectEqual(await run(claude, "settings", "set", "reduce-hints", other).value.status, 0, "already so: nothing to ask")
      let back = run(claude, "settings", "set", "reduce-hints", before ? "on" : "off")
      _ = try await question("changing it back")
      try await AgentDialogE2E.answer(ctx, AgentSettingModalView.dont, in: w)
      let denied = await back.value
      ctx.expectEqual(denied.status, DewCommands.notAllowedCode, "Don't (\(denied.stderr))")
      ctx.expect(denied.stderr.contains("said no"), "saying so", denied.stderr)
      ctx.expectEqual(hints, !before, "nothing changed")
      // And it isn't asked again at once, whatever setting and whichever way in.
      for mcp in [false, true] {
        let quiet = await run(claude, "settings", "set", "theme", "dark", mcp: mcp).value
        ctx.expect(quiet.status == DewCommands.notAllowedCode && quiet.stderr.contains("won't ask them again for 5 minutes"),
                   "kept quiet after Don't", "\(quiet.status) \(quiet.stderr)")
      }
      ctx.expect(!permissions.hasOpenQuestion, "no card")

      // 2. Closed without an answer, as Don't.
      let gemini = agent("Gemini CLI")
      let closing = run(gemini, "settings", "set", "reduce-hints", before ? "on" : "off")
      permissions.dismissed(try await question("one that's closed"))
      let closed = await closing.value
      ctx.expect(closed.status == DewCommands.notAllowedCode && closed.stderr.contains("closed"), "closed: refused", "\(closed.status) \(closed.stderr)")
      ctx.expectEqual(hints, !before, "closed: nothing changed")

      // 3. The setting changed while the card was up: a yes is only for what the card said.
      let late = run(codex, "settings", "set", "reduce-hints", before ? "on" : "off")
      _ = try await question("one overtaken")
      app.setBoolPreference(.reduceHints, before)
      try await AgentDialogE2E.answer(ctx, AgentSettingModalView.change, in: w)
      let overtaken = await late.value
      ctx.expect(overtaken.status == 1 && overtaken.stderr.contains("changed while Dew was asking"), "nothing set", "\(overtaken.status) \(overtaken.stderr)")

      // 4. A list's item, through the real `dew mcp`; an address is shown whole.
      let keywords = env.settings.settings.siteSearchShortcuts
      ctx.onCleanup { env.settings.settings.siteSearchShortcuts = keywords }
      let (_, scratch) = try await dewTool(ctx, delegate)
      let client = try MCPTestClient(tool: DewInstaller.tool(inApp: Bundle.main.bundleURL), profile: delegate.options.resolvedUserDataDirectory.path, cwd: scratch)
      ctx.onCleanup { client.stop() }
      _ = try await client.call(ctx, "initialize", ["protocolVersion": "2025-06-18", "capabilities": [:] as [String: Any], "clientInfo": ["name": "e2e", "version": "1"]])
      client.notify("notifications/initialized")
      let throughMCP = Task { @MainActor () -> Ran in
        let result = try await client.call(ctx, "tools/call", ["name": "settings", "arguments": ["args": ["set", "site-search", "e2eq", "search.example/?q=%s"]]])
        return Ran(status: result["isError"] as? Bool == true ? 1 : 0, stderr: MCPTestClient.text(result))
      }
      let keyword = try await question("dew mcp's change")
      ctx.expectEqual([keyword.proposal.place, keyword.proposal.old], ["Site Search › e2eq", "nothing"], "a new keyword")
      ctx.expectEqual(keyword.proposal.new, "https://search.example/?q=%s", "the whole address")
      try await AgentDialogE2E.answer(ctx, AgentSettingModalView.change, in: w)
      let set = try await throughMCP.value
      ctx.expectEqual(set.status, 0, "dew mcp: Change sets it (\(set.stderr))")
      ctx.expectEqual(env.settings.settings.siteSearchShortcuts["e2eq"], "https://search.example/?q=%s", "that keyword")

      // 5. What no card asks about: the agents' own switches, removing, a value it doesn't take, and a caller Dew can't name.
      let cursor = agent("Cursor")
      let nameless = agent(AgentIdentity.unknownProgramName, kind: .unknown, session: .none)
      for (who, args, status) in [(cursor, ["settings", "set", "full-access", "on"], Int32(1)), (cursor, ["settings", "set", "command-line", "off"], 1),
                                  (cursor, ["settings", "remove", "site-search", "e2eq"], 1), (cursor, ["settings", "set", "reduce-hints", "maybe"], 2),
                                  (nameless, ["settings", "set", "reduce-hints", other], 1)] {
        for mcp in [false, true] {
          let refused = await dewAs(who, commands, args, client: mcp ? DewRequest.agentToolClient : nil)
          ctx.expectEqual(refused.status, status, "\(who.name): dew \(args.joined(separator: " ")) is refused (\(refused.stderr))")
          ctx.expect(!permissions.hasOpenQuestion, "without a card")
        }
      }
      ctx.expect(!app.preferences.agentsFullAccess && app.preferences.allowCommandLineControl, "the switches stay")
      ctx.expectEqual(hints, before, "and so does the setting")

      // 6. No answer: refused in time, the card gone with it, and a short quiet.
      AgentPermissions.waitLimit = 3
      let unanswered = run(cursor, "settings", "set", "reduce-hints", other)
      _ = try await question("one nobody answers")
      let gaveUp = await unanswered.value
      ctx.expect(gaveUp.status == DewCommands.unansweredCode && gaveUp.stderr.contains("didn't answer"), "no answer", "\(gaveUp.status) \(gaveUp.stderr)")
      ctx.expect(!permissions.hasOpenQuestion && Self.settingCards(app) == 0, "the card went too")
      ctx.expectEqual(hints, before, "nothing changed")
      let again = await run(cursor, "settings", "set", "reduce-hints", other).value
      ctx.expect(again.status == DewCommands.notAllowedCode && again.stderr.contains("won't ask them again"), "not asked again at once", "\(again.status) \(again.stderr)")

      // 7. Full access on: no card, as before.
      app.setBoolPreference(.agentsFullAccess, true)
      ctx.expectEqual(await run(cursor, "settings", "set", "reduce-hints", other).value.status, 0, "Full access on: it changes")
      ctx.expect(hints == !before && !permissions.hasOpenQuestion, "without asking")
    }

    s.test("dew cli: with Full access off, an agent's change to a shortcut or a button and its look at history ask the person; resets, setups and deleting wait for Full access",
           timeout: 240, requires: [.shellDriver]) { [self] ctx in
      let (_, w) = try await ctx.shell()
      let (delegate, app, permissions) = try askingAboutSettings(ctx)
      let commands = DewCommands(appDelegate: delegate)
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      // Its start time exactly, as Dew reads it: an answer for a session holds while that very process runs.
      let process = AgentSession(pid: getpid(), started: LiveProcessTable().process(getpid())?.started ?? 0)
      @MainActor func agent(_ name: String, kind: AgentIdentity.Kind = .agent, session: AgentIdentity.SessionKind = .own) -> AgentIdentity {
        AgentIdentity(name: name, key: "cmd:\(name.lowercased().replacingOccurrences(of: " ", with: "-"))@E2ETEST001", kind: kind,
                      session: process, sessionKind: session,
                      signer: .developer(team: "E2ETEST001", identifier: "e2e", name: "Example"))
      }
      // Agents of this test's own: after a Don't, Dew asks nothing for that agent for a while.
      let windsurf = agent("Windsurf"), zed = agent("Zed")
      let nameless = agent(AgentIdentity.unknownProgramName, kind: .unknown, session: .none)
      @MainActor func run(_ who: AgentIdentity, _ args: [String]) -> Task<Ran, Never> {
        Task { @MainActor in
          let result = await dewAs(who, commands, args)
          return Ran(status: result.status, stderr: result.stderr)
        }
      }
      let id = CommandID.newPage
      let keys = env.shortcuts.shortcuts(for: id), layout = app.preferences.buttonLayout
      ctx.onCleanup {
        env.shortcuts.setShortcuts(keys, for: id)
        app.preferences.buttonLayout = layout
        for question in permissions.questions where question.kind == .history { permissions.dismissed(question) }
      }

      // One shortcut: the card says which command, and its keys now and after. Change sets it.
      let shortcut = run(windsurf, ["shortcuts", "add", id.rawValue, "ctrl+opt+shift+9"])
      let asking = try await settingQuestion(ctx, permissions, in: w, "a shortcut")
      ctx.expect(asking.title.hasSuffix("wants to change a shortcut"), "what it wants", asking.title)
      ctx.expect(asking.proposal.place.hasPrefix("Shortcuts › ") && asking.proposal.old != asking.proposal.new, "which, and both", "\(asking.proposal)")
      ctx.expectEqual(env.shortcuts.shortcuts(for: id), keys, "nothing changed yet")
      await AgentDialogE2E.pastCornerGuard(ctx)
      ctx.capture(w, "agent shortcut question")
      try await AgentDialogE2E.answer(ctx, AgentSettingModalView.change, in: w)
      let added = await shortcut.value
      ctx.expectEqual(added.status, 0, "Change: it goes ahead (\(added.stderr))")
      ctx.expectEqual(env.shortcuts.shortcuts(for: id).count, keys.count + 1, "and the keys are there")

      // One button: the card says the change; Don't leaves the bars.
      let button = run(zed, ["buttons", "add", "Pin", "page"])
      let moving = try await settingQuestion(ctx, permissions, in: w, "a button")
      ctx.expect(moving.title.hasSuffix("wants to change a button"), "what it wants", moving.title)
      ctx.expect(moving.proposal.old == nil && moving.proposal.new.hasPrefix("Add ") && !moving.proposal.new.hasSuffix("?"), "the change in words", moving.proposal.new)
      await AgentDialogE2E.pastCornerGuard(ctx)
      ctx.capture(w, "agent button question")
      try await AgentDialogE2E.answer(ctx, AgentSettingModalView.dont, in: w)
      ctx.expectEqual(await button.value.status, DewCommands.notAllowedCode, "Don't")
      ctx.expect(app.preferences.buttonLayout == layout, "the bars stay")

      // History: asked about on its own, once or for the session; the session's yes holds for the next look.
      let history = run(windsurf, ["history"])
      try await ctx.waitUntil("Dew asks about history", timeout: 10) { permissions.questions.contains { $0.kind == .history } }
      let looking = try ctx.unwrap(permissions.questions.first { $0.kind == .history }, "the question")
      ctx.expectEqual(AgentPermissionModalView.lengths(looking, everySite: false), [.once, .session], "never for good")
      await AgentDialogE2E.pastCornerGuard(ctx)
      ctx.capture(w, "agent history question")
      permissions.answer(looking, .session)
      ctx.expectEqual(await history.value.status, 0, "allowed")
      ctx.expectEqual(await run(windsurf, ["history", "--limit", "5000"]).value.status, 0, "and again without asking")
      ctx.expect(!permissions.hasOpenQuestion, "no card")

      // Looking is free; what waits for Full access, and a caller Dew can't name, gets no card.
      let free = [["shortcuts"], ["buttons"], ["shortcuts", "like", "arc", "--dry-run"]]
      let held = [["shortcuts", "reset", "--all"], ["shortcuts", "like", "arc"], ["buttons", "reset"], ["buttons", "reset-icons"], ["setup", "undo"],
                  ["run", CommandID.putBackSetup.rawValue], ["run", CommandID.deleteAllEmptyWorkspaces.rawValue], ["workspaces", "delete", "1"]]
      for args in free { ctx.expectEqual(await run(zed, args).value.status, 0, "dew \(args.joined(separator: " ")) is free") }
      for args in held {
        let refused = await run(zed, args).value
        ctx.expect(refused.status != 0 && refused.stderr.contains("Full access"), "dew \(args.joined(separator: " ")) waits for Full access", "\(refused.status) \(refused.stderr)")
      }
      for args in [["shortcuts", "add", id.rawValue, "ctrl+opt+shift+8"], ["buttons", "add", "Pin", "page"], ["history"]] {
        ctx.expect(await run(nameless, args).value.status != 0, "a caller Dew can't name: dew \(args.joined(separator: " ")) is refused")
      }
      ctx.expect(!permissions.hasOpenQuestion, "without a card")

      // Full access on: no card.
      app.setBoolPreference(.agentsFullAccess, true)
      ctx.expectEqual(await run(zed, ["buttons", "add", "Pin", "page"]).value.status, 0, "Full access on: it changes")
      ctx.expectEqual(await run(nameless, ["history"]).value.status, 0, "and history is read")
      ctx.expect(!permissions.hasOpenQuestion, "without asking")
    }

    s.test("dew cli: a private workspace can't be renamed, archived or deleted from outside, and isn't found by its name or id",
           timeout: 120, requires: [.shellDriver]) { [self] ctx in
      _ = try await ctx.shell()
      let (delegate, app, _) = try askingAboutSettings(ctx)
      let commands = DewCommands(appDelegate: delegate)
      let codex = AgentIdentity(name: "Codex", key: "cmd:codex@E2ETEST001", kind: .agent, session: Self.thisProcess(), sessionKind: .own,
                                signer: .developer(team: "E2ETEST001", identifier: "e2e", name: "Example"))
      let front = app.currentWorkspaceID
      let secret = app.actions.createWorkspace(title: "E2E secret", icon: Workspace.incognitoIcon, isPrivate: true)
      ctx.onCleanup {
        app.actions.deleteWorkspace(secret, undoable: false)
        if let front { app.goToWorkspace(front, opensNewPage: false) }
      }
      let number = try ctx.unwrap(app.sidebarWorkspaces.firstIndex { $0.id == secret.id }, "its place in the sidebar") + 1
      for full in [false, true] {
        app.setBoolPreference(.agentsFullAccess, full)
        for verb in [["rename", "\(number)", "Mine"], ["archive", "\(number)"], ["delete", "\(number)"]] {
          let refused = await dewAs(codex, commands, ["workspaces"] + verb)
          ctx.expectEqual(refused.status, 3, "dew workspaces \(verb[0]), Full access \(full) (\(refused.stderr))")
        }
        for ref in ["E2E secret", secret.id.uuidString] {
          let missing = await dewAs(codex, commands, ["workspaces", "go", ref])
          ctx.expect(missing.status == 1 && missing.stderr.contains("no workspace"), "not found by \(ref)", "\(missing.status) \(missing.stderr)")
        }
      }
      let shown = await dewAs(codex, commands, ["workspaces", "go", "\(number)"])
      let answer = "\(shown.json ?? "")"
      ctx.expect(shown.status == 0 && !answer.contains("E2E secret") && !answer.contains(secret.id.uuidString), "by its number, unnamed", answer + shown.stderr)
      ctx.expect(app.library.workspace(withID: secret.id)?.title == "E2E secret", "and it's as it was")
    }

    s.test("dew cli: Claude Code changes a setting while a mini-window is in front (Full access off)",
           timeout: 120, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { [self] ctx in
      let (d, w) = try await ctx.shell()
      let (delegate, app, permissions) = try askingAboutSettings(ctx)
      let (dewArgs, scratch) = try await dewTool(ctx, delegate)
      let tool = DewInstaller.tool(inApp: Bundle.main.bundleURL), profile = delegate.options.resolvedUserDataDirectory.path
      // A script named claude that an interpreter runs is Claude Code to the parent walk.
      let folder = scratch.appendingPathComponent("agent", isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let claude = try DewShell.scriptShell(named: "claude", in: folder)
      let agentKey = try ctx.unwrap(KnownAgent.key(ofCommand: "claude-code", place: claude.script.resolvingSymlinksInPath().path), "Claude Code's key")
      let agent = try DewShell(tool: tool, profile: profile, folder: scratch, shell: claude)
      let own = try DewShell(tool: tool, profile: profile, folder: scratch)
      ctx.onCleanup {
        agent.end()
        own.end()
        for session in Self.agentSessions?(agentKey) ?? [] { _ = await dewArgs(["session", "end", session]) }
      }
      let before = app.preferences.reduceHints
      let other = before ? "off" : "on"

      let (_, tab, mini) = try await ctx.externalMiniWindow(d, "/theme/blue.html")
      let running = Task { @MainActor () -> Ran in
        let result = await agent.run(["settings", "set", "reduce-hints", other])
        return Ran(status: result.status, stderr: result.stderr)
      }
      let asking = try await settingQuestion(ctx, permissions, in: w, "Claude Code's change")
      ctx.expectEqual(asking.agent.key, agentKey, "about Claude Code")
      ctx.expect(AgentSettingModalView.noticeText(asking)?.hasPrefix("Dew can't confirm this is Claude Code") == true, "unsigned here, and its card says so",
                 AgentSettingModalView.noticeText(asking) ?? "none")
      ctx.expect(E2EViewFrames.frame("promptModal.button.\(AgentSettingModalView.change)", in: mini) == nil, "in the main window, not over the mini-window's page")
      ctx.expect(mini.isVisible && d.e2eMiniWindow(tabID: tab.id.uuidString) === mini, "the mini-window stays")
      await AgentDialogE2E.pastCornerGuard(ctx)
      ctx.capture(w, "agent setting question beside a mini-window")
      ctx.capture(mini, "mini-window while Dew asks")
      try await AgentDialogE2E.answer(ctx, AgentSettingModalView.change, in: w)
      let ran = await running.value
      ctx.expectEqual(ran.status, 0, "Change: it goes ahead (\(ran.stderr))")
      ctx.expect(ran.stderr.contains("waiting for the person"), "the tool said it was waiting", ran.stderr)
      ctx.expectEqual(app.preferences.reduceHints, !before, "and the setting changed")

      // A shell no agent runs changes it as before.
      let free = await own.run(["settings", "set", "reduce-hints", before ? "on" : "off"])
      ctx.expect(free.status == 0 && app.preferences.reduceHints == before, "the person's own shell isn't held", "\(free.status) \(free.stderr)")
    }
  }

  /// Full access off and Dew asking, without bouncing the Dock or notifying; put back after.
  @MainActor private func askingAboutSettings(_ ctx: E2EContext) throws -> (AppDelegate, AppState, AgentPermissions) {
    let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
    let app = try ctx.unwrap(delegate.appState, "app state")
    let permissions = try ctx.unwrap(delegate.agentPermissions, "agent permissions")
    let asked = permissions.asks, attention = permissions.drawsAttention, limit = AgentPermissions.waitLimit
    let full = app.preferences.agentsFullAccess, hints = app.preferences.reduceHints
    permissions.asks = true
    permissions.drawsAttention = false
    AgentPermissions.waitLimit = 20
    app.setBoolPreference(.agentsFullAccess, false)
    ctx.onCleanup {
      if let question = permissions.settingQuestion { permissions.dismissed(question) }
      permissions.asks = asked
      permissions.drawsAttention = attention
      AgentPermissions.waitLimit = limit
      app.setBoolPreference(.agentsFullAccess, full)
      app.setBoolPreference(.reduceHints, hints)
    }
    return (delegate, app, permissions)
  }

  @MainActor private func settingQuestion(_ ctx: E2EContext, _ permissions: AgentPermissions, in w: NSWindow, _ what: String) async throws -> AgentSettingQuestion {
    try await ctx.waitUntil("Dew asks (\(what))", timeout: 10) {
      permissions.settingQuestion != nil && E2EViewFrames.frame("promptModal.button.\(AgentSettingModalView.dont)", in: w) != nil
    }
    return try ctx.unwrap(permissions.settingQuestion, "the open question")
  }

  /// The setting questions showing, in any window.
  @MainActor private static func settingCards(_ app: AppState) -> Int {
    app.allWindows.reduce(0) { count, window in count + window.cards.shownInWindow.filter { if case .agentSetting = $0 { true } else { false } }.count }
  }
}
