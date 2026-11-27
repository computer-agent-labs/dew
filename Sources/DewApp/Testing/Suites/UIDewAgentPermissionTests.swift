import AppKit
import DewCore

/// Per-agent, per-site permission for `dew` (`AgentPermissions`): the real tool, run from a shell that
/// stays up between commands (dew ← sh ← Dew), so the shell is "this session". The first command that reads a page asks
/// in the window, with Dew in the background; Don't allow, Allow once, Allow (this session), a late Always, every
/// site, and Remove in Settings each do what they say, and `dew` can't answer its own question. A site's tools (`dew
/// tools`) are asked about on their own.
extension UISuites {
  /// The short ids of agent `key`'s live sessions, set by the agents' tests' provider (`UIAgentSuiteParts`); nil in a
  /// build without agents' sessions.
  @MainActor static var agentSessions: (@MainActor (String) -> [String])?

  func addDewAgentPermissionTests(_ s: E2ESuite) {
    s.test("dew cli: an agent is asked before it controls a site, and the answers hold",
           timeout: 180, requires: [.shellDriver, .fixtures, .realEngine]) { [self] ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let permissions = try ctx.unwrap(delegate.agentPermissions, "agent permissions")
      let store = permissions.store
      let (dewArgs, scratch) = try await dewTool(ctx, delegate)
      let tool = DewInstaller.tool(inApp: Bundle.main.bundleURL)
      let profile = delegate.options.resolvedUserDataDirectory.path
      // The caller, as the app works it out: no agent above, so the app the shell runs in, which is Dew itself here.
      let key = UISuites.ownAppKey()

      let asked = permissions.asks, attention = permissions.drawsAttention, limit = AgentPermissions.waitLimit
      permissions.asks = true
      permissions.drawsAttention = false
      AgentPermissions.waitLimit = 4
      var shell = try DewShell(tool: tool, profile: profile, folder: scratch)
      ctx.onCleanup {
        shell.end()
        permissions.asks = asked
        permissions.drawsAttention = attention
        AgentPermissions.waitLimit = limit
        for question in permissions.questions { permissions.dismissed(question) }
        store.removeAll(agentKey: key)
        env.modals.dismiss()
      }

      let ws = await d.e2eCreateWorkspace(title: "Agent asks")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      let page = try ctx.fixture("/nav/a.html")
      let site = try ctx.unwrap(AgentSite.site(of: page), "the fixture's site")
      store.removeAll(agentKey: key)

      // Opening and listing pages don't touch their content: no question.
      let opened = await shell.run(["open", page.absoluteString, "--wait", "--timeout", "15"])
      try ctx.require(opened.status == 0, "dew open", opened.stderr)
      let id = try ctx.unwrap((opened.json as? [String: Any])?["id"] as? String, "the new page's id")
      ctx.expectEqual(await shell.run(["tabs"]).status, 0, "dew tabs")
      ctx.expect(!permissions.hasOpenQuestion, "nothing asked for open and tabs")
      // With no answers yet, Settings has no Agent access row.
      try await AgentAccessE2E.open(ctx, env, in: w, waitingForAgents: false)
      ctx.expect(store.grants.isEmpty && E2EViewFrames.frame("preferences.link.advanced.agentAccess", in: w) == nil,
                 "no Agent access row before any agent asked")
      env.modals.dismiss()

      // `dew ui` refuses page views it can't name by the engine's view class (`DewCommands.isPageView`): pinned here.
      let pageView = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: id)!).flatMap { app.runtime.browser(for: $0)?.view },
                                    "the page's view")
      ctx.expect(DewCommands.isPageView(pageView), "the engine's page view is recognised", NSStringFromClass(type(of: pageView)))
      let wasActive = NSApp.isActive
      @MainActor func question(_ what: String) async throws -> AgentQuestion {
        try await ctx.waitUntil("Dew asks (\(what))", timeout: 10) {
          permissions.hasOpenQuestion && E2EViewFrames.frame("promptModal.button.Don't allow", in: w) != nil
        }
        return try ctx.unwrap(permissions.questions.first, "the open question")
      }
      @MainActor func press(_ title: String) async throws {
        try await AgentDialogE2E.answer(ctx, title, in: w)
      }
      /// Settings' Agent access row (`AgentAccessE2E`), then the page of answers (`AgentAccessView`).
      @MainActor func openAgentAccess(capturingRow shot: String? = nil) async throws {
        try await AgentAccessE2E.open(ctx, env, in: w)
        let id = "preferences.link.advanced.agentAccess"
        let link = try await ctx.visibleControl(id, in: w, "the Agent access row", scrollingIn: AgentAccessE2E.list)
        if let shot { ctx.capture(w, shot) }
        await E2EInput.click(at: NSPoint(x: link.midX, y: link.midY), in: w)
        do {
          try await ctx.waitUntil("Agent access opens", timeout: 3) { E2EViewFrames.frame("preferences.sheet.agentAccess", in: w) != nil }
        } catch {
          ctx.log("clicked the row at \(link); now \(String(describing: E2EViewFrames.visibleFrame(id, in: w))), modal \(String(describing: env.modals.modal))")
          throw error
        }
      }
      @MainActor func click(_ id: String, _ what: String, in window: NSWindow? = nil) async throws {
        let target = window ?? w
        let frame = try await ctx.visibleControl(id, in: target, what)
        await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: target)
      }
      /// Agent access: click an answer to pick it, then the button at the bottom ("Remove 1 answer").
      @MainActor func pickAndRemove(_ row: String, _ what: String) async throws {
        try await click("preferences.row.\(row)", what)
        await ctx.sleep(0.3)
        try await click("preferences.button.agentAccess.remove", "Remove 1 answer")
      }
      /// What a run in the background gives back (its JSON as text: a `Task`'s value must be Sendable).
      struct Ran: Sendable { var status: Int32; var stderr: String; var text: String? }
      @MainActor func read() -> Task<Ran, Never> {
        let current = shell
        return Task { @MainActor in
          let result = await current.run(["js", "document.title", "--tab", id])
          return Ran(status: result.status, stderr: result.stderr, text: result.json as? String)
        }
      }

      // 1. The first read asks; dew can't answer it; Don't allow refuses this command and the session's next.
      var running = read()
      let first = try await question("the first read")
      ctx.expectEqual(first.site, site, "about the page's site")
      ctx.expectEqual(first.agent.key, key, "for the caller the app found")
      // Dew itself is the caller: an ad hoc build (a test Mac's) is known by where it is, and the card says it isn't
      // signed; a build a team signed says nothing about its signature.
      let says = AgentPermissionModalView.text(first)
      if key.hasPrefix("app:/") {
        ctx.expect(says.hasPrefix("This app isn't signed.\n\n"), "an unsigned app's card says so", says)
      } else {
        ctx.expect(!says.contains("isn't signed"), "a signed app's card says nothing about it", says)
      }
      ctx.expectEqual(NSApp.isActive, wasActive, "asking doesn't bring Dew forward")
      ctx.capture(w, "agent permission question")
      ctx.expectEqual(await dewArgs(["dialog", "accept"]).status, 1, "dew dialog accept can't answer it")
      ctx.expectEqual(await dewArgs(["ui", "click", "20,20"]).status, 1, "dew ui can't click while it's open")
      ctx.expectEqual(await dewArgs(["ui", "state"]).status, 0, "dew ui state still reads while it's open")
      ctx.expect(permissions.hasOpenQuestion, "still asking")
      try await press("Don't allow")
      var ran = await running.value
      ctx.expectEqual(ran.status, DewCommands.notAllowedCode, "Don't allow: exit \(DewCommands.notAllowedCode)")
      ctx.expect(ran.stderr.contains("waiting for the person"), "the tool said it was waiting", ran.stderr)
      ctx.expect(ran.stderr.contains("didn't allow"), "and why it stopped", ran.stderr)
      let result = await shell.run(["js", "document.title", "--tab", id])
      ctx.expectEqual(result.status, DewCommands.notAllowedCode, "refused again at once in the same session")
      ctx.expect(!permissions.hasOpenQuestion, "without asking again")

      // 2. Settings lists the answer; picking it and Remove take it away.
      try await openAgentAccess()
      ctx.capture(w, "agent answers in settings")
      try await pickAndRemove("agentGrant.\(key).\(site)", "the answer")
      try await ctx.waitUntil("the answer went", timeout: 3) { !store.grants.contains { $0.agentKey == key } }
      env.modals.dismiss()

      // 3. Allow once: this command, and the next asks again; Allow for this session: and the rest don't.
      running = read()
      _ = try await question("after Remove")
      try await press("Allow once")
      ran = await running.value
      ctx.expectEqual(ran.status, 0, "Allow once: \(ran.stderr)")
      ctx.expectEqual(ran.text, "Nav A", "it read the page")
      running = read()
      _ = try await question("after Allow once")
      try await press("Allow for this session")
      ctx.expectEqual(await running.value.status, 0, "Allow for this session")
      ctx.expectEqual(await shell.run(["text", "--tab", id]).status, 0, "the session's next read")
      ctx.expectEqual(await shell.run(["click", "5,5", "--tab", id]).status, 0, "and input")
      ctx.expect(!permissions.hasOpenQuestion, "without asking")

      // 4. An agent: a shell run as claude (`argv[0]`) is Claude Code to the parent walk, a session of its own. Nobody answers: exit 8,
      // and the question stays; a late Always holds, in its next session too.
      let agentFolder = scratch.appendingPathComponent("agent", isDirectory: true)
      try FileManager.default.createDirectory(at: agentFolder, withIntermediateDirectories: true)
      let claude = agentFolder.appendingPathComponent("claude")
      // A link, not a copy: macOS kills a copied /bin/sh (its signature is the system's).
      try FileManager.default.createSymbolicLink(at: claude, withDestinationURL: URL(fileURLWithPath: "/bin/sh"))
      let agentKey = "claude-code"
      store.removeAll(agentKey: agentKey)
      ctx.onCleanup { store.removeAll(agentKey: agentKey) }
      // Its sessions end with the test, their threads in Agents archived.
      ctx.onCleanup {
        for session in Self.agentSessions?(agentKey) ?? [] { _ = await dewArgs(["session", "end", session]) }
      }
      shell.end()
      shell = try DewShell(tool: tool, profile: profile, folder: scratch, shell: claude)
      running = read()
      let agentQuestion = try await question("Claude Code")
      ctx.expectEqual(agentQuestion.agent.key, agentKey, "the caller is Claude Code")
      ctx.expectEqual(agentQuestion.agent.name, "Claude Code", "by name")
      ctx.expectEqual(agentQuestion.agent.sessionKind, .own, "its own process is the session")
      ran = await running.value
      ctx.expectEqual(ran.status, DewCommands.unansweredCode, "unanswered: exit \(DewCommands.unansweredCode)")
      ctx.expect(ran.stderr.contains("haven't answered"), "and says so", ran.stderr)
      ctx.expect(permissions.hasOpenQuestion, "the question stays after the command gave up")
      try await press("Always allow")
      ctx.expectEqual(await shell.run(["js", "1", "--tab", id]).status, 0, "the late answer holds")
      shell.end()
      shell = try DewShell(tool: tool, profile: profile, folder: scratch, shell: claude)
      ctx.expectEqual(await shell.run(["js", "1", "--tab", id]).status, 0, "Always: another session too")

      // 5. Removing the Always in Settings asks again.
      try await openAgentAccess()
      try await pickAndRemove("agentGrant.\(agentKey).\(site)", "the Always")
      try await ctx.waitUntil("the Always went", timeout: 3) { !store.grants.contains { $0.agentKey == agentKey } }
      env.modals.dismiss()
      running = read()
      _ = try await question("after removing Always")
      try await press("Don't allow")
      ctx.expectEqual(await running.value.status, DewCommands.notAllowedCode, "asked again, and refused")

      // 6. Every site: chosen on the question, another site doesn't ask; removing it in Settings asks again.
      let file = scratch.appendingPathComponent("every-site.html")
      try Data("<title>Every site</title><p>files</p>".utf8).write(to: file)
      // In the person's workspace: a page in an agent run's own thread in Agents is that run's alone, and the next
      // shell below is another run.
      let fileOpened = await shell.run(["open", file.absoluteString, "--workspace", ws, "--wait", "--timeout", "15"])
      try ctx.require(fileOpened.status == 0, "dew open a file", fileOpened.stderr)
      let fileID = try ctx.unwrap((fileOpened.json as? [String: Any])?["id"] as? String, "the file page's id")
      shell.end()
      shell = try DewShell(tool: tool, profile: profile, folder: scratch, shell: claude)
      running = read()
      _ = try await question("before every site")
      ctx.expect(E2EViewFrames.frame("promptModal.button.Allow this session", in: w) != nil, "this site, this session, first")
      ctx.expect(try await AgentDialogE2E.listHasRow(ctx, w, list: "promptModal.button.Allow this session.list", 3),
                 "this session, Allow once, a line and Always allow in its list, for this site")
      try await AgentDialogE2E.pick(ctx, w, control: "agentPermission.scope", row: "agentPermission.scope.list.1")
      try await ctx.waitUntil("the answer goes for every site", timeout: 3) {
        E2EViewFrames.frame("promptModal.button.Allow this session", in: w) == nil
      }
      ctx.expect(!(try await AgentDialogE2E.listHasRow(ctx, w, list: "promptModal.button.Allow every site.list", 3)),
                 "no Allow once for every site: its list has this session, a line and Always allow every site")
      ctx.expect(!store.grants.contains { $0.agentKey == agentKey && $0.everySite }, "choosing Every site grants nothing by itself")
      ctx.expect(E2EViewFrames.frame("promptModal.button.Allow every site", in: w) != nil, "the main button says every site")
      ctx.capture(w, "agent permission every site")
      // Its buttons say every site.
      try await press("Always allow every site")
      ctx.expectEqual(await running.value.status, 0, "allowed on every site")
      ctx.expect(store.grants.contains { $0.agentKey == agentKey && $0.everySite }, "kept as every site")
      ctx.expectEqual(await shell.run(["text", "--tab", fileID]).status, 0, "another site")
      ctx.expect(!permissions.hasOpenQuestion, "without asking")
      // Another agent's answers beside Claude Code's (put there for the test), so the page shows two agents. Choosing
      // Codex in the menu narrows the list to its answers, and the button then takes away all of Codex's, and no more.
      let otherKey = "codex"
      ctx.onCleanup { store.removeAll(agentKey: otherKey) }
      for other in ["github.com", "ycombinator.com"] {
        store.record(AgentGrant(agentKey: otherKey, agentName: "Codex", site: other, scope: .always, allowed: true),
                     session: AgentSession(pid: 1, started: 0))
      }
      try await openAgentAccess(capturingRow: "agent access row")
      ctx.capture(w, "agent access page")
      try await click("preferences.menu.agentAccess.agent", "the agent menu")
      var menu: NSWindow?
      try await ctx.waitUntil("the agent menu opens", timeout: 3) {
        menu = NSApp.windows.first { $0.isVisible && E2EViewFrames.frame("preferences.menuCell.agentAccess.\(otherKey)", in: $0) != nil }
        return menu != nil
      }
      // The popover grows out of the button: until it's done AppKit already gives its whole frame, but a click lands on
      // nothing (test Mac, 2026-11-13: 27 × 16 on screen when the test clicked, 226 × 122 after). Click once the window
      // server shows it whole.
      let popover = try ctx.unwrap(menu, "the menu")
      try await ctx.waitUntil("the agent menu shown whole", timeout: 3) {
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(popover.windowNumber)) as? [[String: Any]])?.first,
              let bounds = (info[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }) else { return false }
        return abs(bounds.width - popover.frame.width) < 1 && abs(bounds.height - popover.frame.height) < 1
      }
      try await click("preferences.menuCell.agentAccess.\(otherKey)", "Codex in the menu", in: popover)
      try await ctx.waitUntil("only Codex's answers", timeout: 3) {
        E2EViewFrames.frame("preferences.row.agentGrant.\(agentKey).everySite", in: w) == nil
          && E2EViewFrames.frame("preferences.row.agentGrant.\(otherKey).github.com", in: w) != nil
      }
      ctx.capture(w, "agent access codex")
      try await click("preferences.button.agentAccess.remove", "Remove Codex's answers")
      try await ctx.waitUntil("Codex's answers went", timeout: 3) { !store.grants.contains { $0.agentKey == otherKey } }
      ctx.expect(store.grants.contains { $0.agentKey == agentKey && $0.everySite }, "Claude Code's answer stays")
      try await pickAndRemove("agentGrant.\(agentKey).everySite", "every site")
      try await ctx.waitUntil("every site went", timeout: 3) { !store.grants.contains { $0.agentKey == agentKey && $0.everySite } }
      env.modals.dismiss()
      let fileRead = Task { @MainActor [shell] in await shell.run(["text", "--tab", fileID]).status }
      let again = try await question("after removing every site")
      ctx.expectEqual(again.site, "files", "about the file's site")
      try await press("Don't allow")
      ctx.expectEqual(await fileRead.value, DewCommands.notAllowedCode, "asked again, and refused")
    }

    s.test("dew cli: a hub session's asks come up in its chat in Agents, with the dialog's answers, never over the person's page",
           timeout: 180, requires: [.shellDriver, .fixtures, .realEngine]) { [self] ctx in
      // An outside agent's ask to control a site goes to its own chat, as its other asks do; its history keeps how it
      // ended; archiving the chat takes it back.
      let (_, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let permissions = try ctx.unwrap(delegate.agentPermissions, "agent permissions")
      let store = permissions.store
      let (dewArgs, scratch) = try await dewTool(ctx, delegate)
      let tool = DewInstaller.tool(inApp: Bundle.main.bundleURL)
      let key = UISuites.ownAppKey()
      let asked = permissions.asks, attention = permissions.drawsAttention, limit = AgentPermissions.waitLimit
      permissions.asks = true
      permissions.drawsAttention = false
      AgentPermissions.waitLimit = 20
      var shell = try DewShell(tool: tool, profile: delegate.options.resolvedUserDataDirectory.path, folder: scratch)
      ctx.onCleanup {
        shell.end()
        permissions.asks = asked
        permissions.drawsAttention = attention
        AgentPermissions.waitLimit = limit
        for question in permissions.questions { permissions.dismissed(question) }
        store.removeAll(agentKey: key)
        env.modals.dismiss()
      }
      store.removeAll(agentKey: key)

      let started = await shell.run(["session", "start", "E2E asks in chat", "--no-window"])
      try ctx.require(started.status == 0, "dew session start", started.stderr)
      let short = try ctx.unwrap((started.json as? [String: Any])?["short"] as? String, "the session")
      let threadID = try ctx.unwrap(((started.json as? [String: Any])?["thread"] as? String).flatMap(UUID.init(uuidString:)), "its thread")
      ctx.onCleanup {
        _ = await shell.run(["session", "end", short])
        app.actions.deleteAgentThread(threadID)
      }
      let page = try ctx.fixture("/nav/a.html")
      let opened = await shell.run(["open", page.absoluteString, "--session", short, "--wait", "--timeout", "15"])
      try ctx.require(opened.status == 0, "dew open --session", opened.stderr)
      let id = try ctx.unwrap((opened.json as? [String: Any])?["id"] as? String, "the session's page")
      ctx.expect(!permissions.hasOpenQuestion, "opening a page asks nothing")
      // The person is looking at its chat in Agents.
      ctx.expect(app.actions.openAgentThreadChat(threadID), "its chat opens")

      struct Ran: Sendable { var status: Int32; var stderr: String }
      @MainActor func read() -> Task<Ran, Never> {
        let current = shell
        return Task { @MainActor in
          let result = await current.run(["js", "document.title", "--tab", id, "--session", short])
          return Ran(status: result.status, stderr: result.stderr)
        }
      }
      @MainActor func asking(_ what: String) async throws -> AgentQuestion {
        try await ctx.waitUntil("Dew asks in the chat (\(what))", timeout: 10) {
          permissions.questions.first?.threadID == threadID && E2EViewFrames.frame("agents.outside.dewAsk", in: w) != nil
            && E2EViewFrames.frame("promptModal.button.Don't allow", in: w) != nil
        }
        return try ctx.unwrap(permissions.questions.first, "the open question")
      }
      @MainActor func ending(_ question: AgentQuestion) -> AgentThreadEvent? {
        let events: [AgentThreadEvent] = app.library.agentThreadEvents(threadID)
        return events.last { (event: AgentThreadEvent) -> Bool in event.kind == .answer && event.requestID == question.id }
      }

      // 1. Asked in the chat, not over the person's page: no dialog anywhere; the thread needs the person; its row says
      // what it wants without the site (the history syncs); `dew` can't answer it.
      var running = read()
      let first = try await asking("the first read")
      ctx.expect(app.allWindows.allSatisfy { window in !window.modals.stack.contains { $0.id == ModalPresenter.Modal.agentPermission(first).id } },
                 "no dialog in any window")
      let events: [AgentThreadEvent] = app.library.agentThreadEvents(threadID)
      let row: AgentThreadEvent? = events.last { (event: AgentThreadEvent) -> Bool in event.kind == .prompt && event.requestID == first.id }
      let wanted: String = AgentPermissionModalView.asker(first.agent) + " wants to control a site"
      ctx.expectEqual(row?.text, wanted, "its row, without the site")
      ctx.expect(app.library.agentThread(threadID)?.needsYou == true, "the thread needs the person")
      ctx.expectEqual(app.library.agentThread(threadID)?.pendingRequest?.id, first.id, "its waiting request is the ask")
      ctx.expect(E2EViewFrames.frame("agentPermission.scope", in: w) != nil, "the dialog's every-site choice is there")
      // Another process's `dew` while the read waits: it can't click the card (the chat is hidden from agents, and no
      // `dew ui` acts while an ask is open).
      let probe = await dewArgs(["ui", "click", "20,20"])
      ctx.expectEqual(probe.status, 1, "dew ui can't click while it's open")
      ctx.expect((probe.stderr + probe.stdout).contains("only they can answer"), "refused as the person's to answer", probe.stderr + probe.stdout)
      ctx.expect(permissions.questions.first === first, "the same ask is still open")
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "dew-ask-in-chat")

      // 2. Don't allow: the command is refused; the history says so as the person's answer; the ✋ goes.
      try await AgentDialogE2E.answer(ctx, "Don't allow", in: w)
      var result = await running.value
      ctx.expectEqual(result.status, DewCommands.notAllowedCode, "Don't allow: exit 7")
      ctx.expectEqual(ending(first)?.text, "Don't allow", "the answer under its row")
      ctx.expectEqual(ending(first)?.author, .person, "as the person's")
      ctx.expect(app.library.agentThread(threadID)?.needsYou == false, "the thread doesn't need the person any more")
      store.removeAll(agentKey: key)

      // 3. Allow this session: the command goes on, and the next read isn't asked.
      running = read()
      let second = try await asking("after Don't allow was removed")
      try await AgentDialogE2E.answer(ctx, "Allow this session", in: w)
      result = await running.value
      ctx.expect(result.status == 0, "allowed: the read goes on", result.stderr)
      ctx.expectEqual(ending(second)?.text, "Allow this session", "its answer in the button's words")
      ctx.expectEqual(await read().value.status, 0, "the next read isn't asked")
      ctx.expect(!permissions.hasOpenQuestion, "nothing asked the second time")
      store.removeAll(agentKey: key)

      // 4. The chat archived while it asks: the command is refused, its row says it closed, and nothing comes up
      // in the front window instead.
      running = read()
      let third = try await asking("before the archive")
      app.actions.archiveAgentThreads([threadID])
      result = await running.value
      ctx.expectEqual(result.status, DewCommands.notAllowedCode, "archived: exit 7")
      ctx.expectEqual(ending(third)?.text, "Closed", "its row says it closed")
      ctx.expect(!permissions.hasOpenQuestion, "no question left")
      let dialog = ModalPresenter.Modal.agentPermission(third).id
      ctx.expect(app.allWindows.allSatisfy { window in !window.modals.stack.contains { $0.id == dialog } }, "no dialog instead, in any window")
    }

    s.test("dew cli: a site's tools are asked about on their own, apart from controlling it",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { [self] ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let permissions = try ctx.unwrap(delegate.agentPermissions, "agent permissions")
      let store = permissions.store
      let (dewArgs, scratch) = try await dewTool(ctx, delegate)
      let tool = DewInstaller.tool(inApp: Bundle.main.bundleURL)
      let profile = delegate.options.resolvedUserDataDirectory.path
      let key = UISuites.ownAppKey()
      try ctx.require(EngineWiring.webMCPAtLaunch, "test launches turn pages' tools on")

      let asked = permissions.asks, attention = permissions.drawsAttention, limit = AgentPermissions.waitLimit
      permissions.asks = true
      permissions.drawsAttention = false
      AgentPermissions.waitLimit = 4
      let shell = try DewShell(tool: tool, profile: profile, folder: scratch)
      ctx.onCleanup {
        shell.end()
        permissions.asks = asked
        permissions.drawsAttention = attention
        AgentPermissions.waitLimit = limit
        for question in permissions.questions { permissions.dismissed(question) }
        store.removeAll(agentKey: key)
        env.modals.dismiss()
      }
      let ws = await d.e2eCreateWorkspace(title: "Agent tools")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      let page = try ctx.fixture("/agent/webmcp.html")
      let site = try ctx.unwrap(AgentSite.site(of: page), "the fixture's site")
      store.removeAll(agentKey: key)
      // Control on every site, answered before: it doesn't cover a site's tools.
      store.record(AgentGrant(agentKey: key, agentName: "Dew", site: site, scope: .always, allowed: true, everySite: true),
                   session: AgentSession(pid: 1, started: 0))
      let opened = await shell.run(["open", page.absoluteString, "--wait", "--timeout", "15"])
      try ctx.require(opened.status == 0, "dew open", opened.stderr)
      let id = try ctx.unwrap((opened.json as? [String: Any])?["id"] as? String, "the new page's id")
      try await ctx.waitUntil("the page registered its tools", timeout: 5) {
        await shell.run(["js", "typeof document.modelContext", "--tab", id]).json as? String == "object"
      }
      ctx.expect(!permissions.hasOpenQuestion, "control on every site: dew js doesn't ask")

      @MainActor func question(_ what: String) async throws -> AgentQuestion {
        try await ctx.waitUntil("Dew asks (\(what))", timeout: 10) {
          permissions.hasOpenQuestion && E2EViewFrames.frame("promptModal.button.Don't allow", in: w) != nil
        }
        return try ctx.unwrap(permissions.questions.first, "the open question")
      }
      @MainActor func press(_ title: String) async throws {
        try await AgentDialogE2E.answer(ctx, title, in: w)
      }
      struct Ran: Sendable { var status: Int32; var stderr: String }
      @MainActor func run(_ args: [String]) -> Task<Ran, Never> {
        Task { @MainActor in
          let result = await shell.run(args + ["--tab", id])
          return Ran(status: result.status, stderr: result.stderr)
        }
      }

      // 1. Nobody answers: exit 8, as for control.
      var listing = run(["tools"])
      let first = try await question("the first listing")
      ctx.expectEqual(first.kind, .tools, "about the site's tools")
      ctx.expectEqual(first.site, site, "and its site")
      ctx.expectEqual(AgentPermissionModalView.title(first), "\(AgentPermissionModalView.asker(first.agent)) wants to use tools from \(site)", "the card's title")
      // The card asked last (a control question, with its scope choice) can still be on its way out when this one's
      // question comes: the tools card itself never offers Every site.
      try await ctx.waitUntil("no Every site choice for tools", timeout: 2) {
        E2EViewFrames.frame("agentPermission.scope", in: w) == nil
      }
      ctx.expect(E2EViewFrames.frame("promptModal.button.Allow this session", in: w) != nil, "the usual answers")
      ctx.capture(w, "agent tools question")
      var ran = await listing.value
      ctx.expectEqual(ran.status, DewCommands.unansweredCode, "unanswered: exit \(DewCommands.unansweredCode)")
      ctx.expect(ran.stderr.contains("use tools from \(site)"), "the tool says what it waited for", ran.stderr)

      // 2. Don't allow: the call is refused (exit 7), and the session's next too; control stays allowed.
      listing = run(["tools", "call", "add", "{\"a\": 2, \"b\": 3}"])
      ctx.expectEqual(permissions.questions.count, 1, "the open question is the one it waits for")
      try await press("Don't allow")
      ran = await listing.value
      ctx.expectEqual(ran.status, DewCommands.notAllowedCode, "Don't allow: exit \(DewCommands.notAllowedCode)")
      ctx.expect(ran.stderr.contains("didn't allow") && ran.stderr.contains("use tools from"), "and why", ran.stderr)
      ctx.expectEqual(await shell.run(["tools", "--tab", id]).status, DewCommands.notAllowedCode, "refused again at once")
      ctx.expectEqual(await shell.run(["js", "1", "--tab", id]).status, 0, "control is its own answer")
      ctx.expect(!permissions.hasOpenQuestion, "without asking")

      // 3. Always: the tools work, and the next call doesn't ask; Settings shows it as the site's tools, and Remove
      // takes it away.
      store.removeAll(agentKey: key)
      listing = run(["tools"])
      _ = try await question("after removing the answers")
      try await press("Always allow")
      ran = await listing.value
      ctx.expectEqual(ran.status, 0, "Always allow: \(ran.stderr)")
      let called = await shell.run(["tools", "call", "add", "{\"a\": 2, \"b\": 3}", "--tab", id])
      ctx.expectEqual(called.status, 0, "dew tools call: \(called.stderr)")
      ctx.expect(!permissions.hasOpenQuestion, "without asking")
      ctx.expect(store.grants.contains { $0.agentKey == key && $0.kind == .tools && !$0.everySite }, "kept as the site's tools")
      // With the site's access answer, one row in Agent access ("Access, Tools"); picking it and Remove takes both.
      store.record(AgentGrant(agentKey: key, agentName: "Dew", site: site, scope: .always, allowed: true),
                   session: AgentSession(pid: 1, started: 0))
      try await AgentAccessE2E.open(ctx, env, in: w, waitingForAgents: false)
      let link = try await ctx.visibleControl("preferences.link.advanced.agentAccess", in: w, "the Agent access row",
                                              scrollingIn: AgentAccessE2E.list)
      await E2EInput.click(at: NSPoint(x: link.midX, y: link.midY), in: w)
      let row = try await ctx.visibleControl("preferences.row.agentGrant.\(key).\(site)", in: w, "the site's row")
      ctx.expect(E2EViewFrames.frame("preferences.row.agentGrant.\(key).\(site).tools", in: w) == nil, "no row of its own for tools")
      await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: w)
      await ctx.sleep(0.3)
      ctx.capture(w, "agent tools answer in settings")
      let remove = try await ctx.visibleControl("preferences.button.agentAccess.remove", in: w, "Remove 1 answer")
      await E2EInput.click(at: NSPoint(x: remove.midX, y: remove.midY), in: w)
      try await ctx.waitUntil("both answers went", timeout: 3) { !store.grants.contains { $0.agentKey == key } }
      env.modals.dismiss()

      // 4. A call that waits behind another while the page goes to another site is asked about that site, not run there.
      // (Access too, for dew js to watch the page.)
      for kind in [AgentGrant.Kind.control, .tools] {
        store.record(AgentGrant(agentKey: key, agentName: "Dew", site: site, scope: .always, allowed: true, kind: kind),
                     session: AgentSession(pid: 1, started: 0))
      }
      var parts = try ctx.unwrap(URLComponents(url: page, resolvingAgainstBaseURL: false), "the fixture's address")
      parts.host = "localhost"
      let moved = try ctx.unwrap(parts.url, "the fixture on localhost")
      let movedSite = try ctx.unwrap(AgentSite.site(of: moved), "localhost's site")
      ctx.expect(movedSite != site, "another site", movedSite)
      let slow = Task { @MainActor in await dewArgs(["tools", "call", "slow", "--tab", id, "--timeout", "5"]).status }
      try await ctx.waitUntil("the slow tool runs", timeout: 5) { await shell.run(["js", "window.__slow === 1", "--tab", id]).json as? Bool == true }
      let queued = run(["tools", "call", "add", "{\"a\": 1, \"b\": 1}"])
      await ctx.sleep(0.3)
      // The page goes to another site (whether or not that address loads, it's localhost's now).
      _ = await dewArgs(["navigate", moved.absoluteString, "--tab", id, "--wait", "--timeout", "5"])
      let movedQuestion = try await question("the queued call, on the new site")
      ctx.expectEqual(movedQuestion.site, movedSite, "about the site the page is on now")
      ctx.expectEqual(movedQuestion.kind, .tools, "and its tools")
      try await press("Don't allow")
      ctx.expectEqual(await queued.value.status, DewCommands.notAllowedCode, "the queued call isn't run there")
      _ = await slow.value
      env.modals.dismiss()

      // 5. Agent access with answers of every kind (made up here, by agents that aren't running), for the screenshots:
      // all agents, Codex's alone, and the Advanced row.
      store.removeAll(agentKey: key)
      let claudeKey = "claude-code", codexKey = "codex"
      ctx.onCleanup { store.removeAll(agentKey: claudeKey); store.removeAll(agentKey: codexKey) }
      store.removeAll(agentKey: claudeKey)
      store.removeAll(agentKey: codexKey)
      // "This session" holds while its process runs: Dew's own stands in for the agents' here.
      let live = try ctx.unwrap(LiveProcessTable().process(getpid()).map { AgentSession(pid: getpid(), started: $0.started) }, "Dew's process")
      @MainActor func seed(_ agentKey: String, _ name: String, _ site: String, _ scope: AgentGrant.Scope, allowed: Bool = true,
                kind: AgentGrant.Kind = .control, everySite: Bool = false) {
        store.record(AgentGrant(agentKey: agentKey, agentName: name, site: site, scope: scope, allowed: allowed, kind: kind,
                                everySite: everySite), session: live)
      }
      seed(claudeKey, "Claude Code", "github.com", .always, everySite: true)
      seed(codexKey, "Codex", "github.com", .always)
      seed(codexKey, "Codex", "github.com", .always, kind: .tools)
      seed(codexKey, "Codex", "shop.example", .always, kind: .tools)
      seed(claudeKey, "Claude Code", "news.example", .session(live))
      seed(codexKey, "Codex", "bank.example", .session(live), allowed: false)
      seed(codexKey, "Codex", "docs.example", .session(live))
      seed(codexKey, "Codex", "docs.example", .session(live), kind: .tools)
      seed(claudeKey, "Claude Code", "mail.example", .once(live, until: Date().addingTimeInterval(600)))
      try await AgentAccessE2E.open(ctx, env, in: w, waitingForAgents: false)
      let accessRow = try await ctx.visibleControl("preferences.link.advanced.agentAccess", in: w, "the Agent access row",
                                                   scrollingIn: AgentAccessE2E.list)
      ctx.capture(w, "agent access row in ai")
      await E2EInput.click(at: NSPoint(x: accessRow.midX, y: accessRow.midY), in: w)
      _ = try await ctx.visibleControl("preferences.row.agentGrant.\(codexKey).docs.example", in: w, "docs.example's row")
      ctx.expect(E2EViewFrames.frame("preferences.row.agentGrant.\(codexKey).github.com", in: w) != nil, "github.com: one row for both")
      ctx.capture(w, "agent access combinations")
      let agentMenu = try await ctx.visibleControl("preferences.menu.agentAccess.agent", in: w, "the agent menu")
      await E2EInput.click(at: NSPoint(x: agentMenu.midX, y: agentMenu.midY), in: w)
      var menu: NSWindow?
      try await ctx.waitUntil("the agent menu opens", timeout: 3) {
        menu = NSApp.windows.first { $0.isVisible && E2EViewFrames.frame("preferences.menuCell.agentAccess.\(codexKey)", in: $0) != nil }
        return menu != nil
      }
      let menuWindow = try ctx.unwrap(menu, "the menu")
      let codexCell = try await ctx.visibleControl("preferences.menuCell.agentAccess.\(codexKey)", in: menuWindow, "Codex in the menu")
      await E2EInput.click(at: NSPoint(x: codexCell.midX, y: codexCell.midY), in: menuWindow)
      try await ctx.waitUntil("only Codex's rows", timeout: 3) {
        E2EViewFrames.frame("preferences.row.agentGrant.\(claudeKey).everySite", in: w) == nil
          && E2EViewFrames.frame("preferences.row.agentGrant.\(codexKey).github.com", in: w) != nil
      }
      await ctx.sleep(0.5)
      ctx.capture(w, "agent access codex combinations")
      env.modals.dismiss()
    }

    s.test("dew cli: console and network ask about every site the page was on, and a follow stops where the page goes elsewhere",
           timeout: 180, requires: [.shellDriver, .fixtures, .realEngine]) { [self] ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let permissions = try ctx.unwrap(delegate.agentPermissions, "agent permissions")
      let store = permissions.store
      let (dew, scratch) = try await dewTool(ctx, delegate)
      let key = UISuites.ownAppKey()
      let asked = permissions.asks, attention = permissions.drawsAttention, limit = AgentPermissions.waitLimit
      permissions.asks = true
      permissions.drawsAttention = false
      AgentPermissions.waitLimit = 20
      ctx.onCleanup {
        permissions.asks = asked
        permissions.drawsAttention = attention
        AgentPermissions.waitLimit = limit
        for question in permissions.questions { permissions.dismissed(question) }
        store.removeAll(agentKey: key)
        env.modals.dismiss()
      }
      let ws = await d.e2eCreateWorkspace(title: "Agent logs")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)

      // Three sites: the fixtures' (allowed for good), the same server as localhost, and a file on this Mac.
      let a = try ctx.fixture("/dew/logs-site.html")
      var parts = try ctx.unwrap(URLComponents(url: try ctx.fixture("/dew/logs-site.html", ["fetch": "1"]), resolvingAgainstBaseURL: false), "B")
      parts.host = "localhost"
      let b = try ctx.unwrap(parts.url, "the page as localhost")
      // Served so the back-forward cache can keep it (`/cacheable/`), without requests going on.
      parts.query = nil
      parts.path = "/cacheable/dew/logs-site.html"
      let quietB = try ctx.unwrap(parts.url, "the cacheable page as localhost")
      let siteA = try ctx.unwrap(AgentSite.site(of: a), "A's site"), siteB = try ctx.unwrap(AgentSite.site(of: b), "B's site")
      try ctx.require(siteA != siteB, "two sites", "\(siteA) \(siteB)")
      let file = scratch.appendingPathComponent("logs-file.html")
      try Data("<title>File</title><script>console.log('dew-site loaded file')</script>".utf8).write(to: file)
      store.removeAll(agentKey: key)
      store.record(AgentGrant(agentKey: key, agentName: "Dew", site: siteA, scope: .always, allowed: true), session: AgentSession(pid: 0, started: 0))

      let opened = await dew(["open", a.absoluteString, "--wait", "--timeout", "15"])
      try ctx.require(opened.status == 0, "dew open", opened.stderr)
      let id = try ctx.unwrap((opened.json as? [String: Any])?["id"] as? String, "the page's id")
      @MainActor func go(_ url: URL, on page: String? = nil) async throws {
        let went = await dew(["navigate", url.absoluteString, "--tab", page ?? id, "--wait", "--timeout", "15"])
        try ctx.require(went.status == 0, "dew navigate \(url.host ?? url.scheme ?? "")", went.stderr)
      }
      @MainActor func question(_ what: String, about site: String) async throws -> AgentQuestion {
        try await ctx.waitUntil("Dew asks (\(what))", timeout: 10) {
          permissions.questions.first?.site == site && E2EViewFrames.frame("promptModal.button.Don't allow", in: w) != nil
        }
        return try ctx.unwrap(permissions.questions.first, "the open question")
      }
      /// A run in the background: what it gave back (a `Task`'s value must be Sendable).
      struct Ran: Sendable { var status: Int32; var stderr: String; var stdout: String }
      @MainActor func later(_ args: [String]) -> Task<Ran, Never> {
        Task { @MainActor in
          let result = await dew(args)
          return Ran(status: result.status, stderr: result.stderr, stdout: result.stdout)
        }
      }
      @MainActor func press(_ title: String) async throws {
        try await AgentDialogE2E.answer(ctx, title, in: w)
      }

      // 1. A follow on the allowed site ends when the page goes to another, and sends nothing from there.
      let networkFollow = later(["network", "--tab", id, "--follow", "--timeout", "20"])
      await ctx.sleep(1.5)
      try await go(b)
      let followed = await networkFollow.value
      ctx.expectEqual(followed.status, 0, "the follow ends: \(followed.stderr)")
      ctx.expect(followed.stdout.contains("\"endedAtSite\""), "where the page went", followed.stdout)
      ctx.expect(!followed.stdout.contains("http://localhost"), "none of the other site's requests", followed.stdout)

      // 2. A listing asks about every site in it, and again about one the page reached while the person answered.
      try await go(a)
      ctx.expectEqual(await dew(["console", "--tab", id]).status, 0, "the console's watch starts on the allowed site")
      try await go(b)
      try await go(a)
      let listing = later(["console", "--tab", id])
      _ = try await question("the other site in the log", about: siteB)
      try await go(file)
      try await press("Allow once")
      // Without reading the sites again after the answer, this listed what the page logged there, unasked.
      _ = try await question("the file the page went to while Dew asked", about: AgentSite.site(of: file) ?? "files")
      try await press("Don't allow")
      let listed = await listing.value
      ctx.expectEqual(listed.status, DewCommands.notAllowedCode, "nothing listed: \(listed.stderr)")

      // 3. A page restored from the back-forward cache makes no request, and a watch of the page's requests alone sees no
      // new context either: the follow still sees it go, by its address. A page of its own, so no console watch is on it.
      let other = await dew(["open", a.absoluteString, "--wait", "--timeout", "15"])
      try ctx.require(other.status == 0, "dew open", other.stderr)
      let page = try ctx.unwrap((other.json as? [String: Any])?["id"] as? String, "the second page's id")
      try await go(quietB, on: page)
      try await go(a, on: page)
      let networkOnly = later(["network", "--tab", page, "--follow", "--timeout", "20"])
      await ctx.sleep(1.5)
      let back = await dew(["back", "--tab", page, "--wait", "--timeout", "15"])
      try ctx.require(back.status == 0, "dew back", back.stderr)
      let restored = await networkOnly.value
      ctx.expectEqual(restored.status, 0, "the follow ends: \(restored.stderr)")
      ctx.expect(restored.stdout.contains("\"endedAtSite\""), "at the restored page's site", restored.stdout)
      ctx.expect(!restored.stdout.contains("http://localhost"), "and sends none of its requests", restored.stdout)
      // That was the cache's restore, not a load: allowed now, the page's console says so.
      store.record(AgentGrant(agentKey: key, agentName: "Dew", site: siteB, scope: .always, allowed: true), session: AgentSession(pid: 0, started: 0))
      let log = await dew(["console", "--tab", page, "-o", scratch.appendingPathComponent("restored.log").path])
      ctx.expectEqual(log.status, 0, "the console, allowed: \(log.stderr)")
      let lines = (try? String(contentsOf: scratch.appendingPathComponent("restored.log"), encoding: .utf8)) ?? ""
      ctx.expect(lines.contains("dew-site restored localhost"), "the page came back from the back-forward cache", lines)
    }

    // A first load's certificate warning is Dew's error card, not a page: an agent pressing its Continue anyway lets the
    // site's certificate through, so `dew ui click` in that window asks for the failing site first, as `dew dialog
    // accept` on the warning does (`requireAgentAccessToCertificateWarnings`).
    s.test("dew cli: a click in a window showing a first load's certificate warning asks for the failing site first; allowed once, Continue anyway opens it",
           timeout: 150, requires: [.shellDriver, .fixtures, .realEngine]) { [self] ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let permissions = try ctx.unwrap(delegate.agentPermissions, "agent permissions")
      let store = permissions.store
      let (_, scratch) = try await dewTool(ctx, delegate)
      let shell = try DewShell(tool: DewInstaller.tool(inApp: Bundle.main.bundleURL), profile: delegate.options.resolvedUserDataDirectory.path,
                               folder: scratch)
      let key = UISuites.ownAppKey()
      let asked = permissions.asks, attention = permissions.drawsAttention, limit = AgentPermissions.waitLimit
      permissions.asks = true
      permissions.drawsAttention = false
      AgentPermissions.waitLimit = 4
      ctx.onCleanup {
        shell.end()
        permissions.asks = asked
        permissions.drawsAttention = attention
        AgentPermissions.waitLimit = limit
        for question in permissions.questions { permissions.dismissed(question) }
        store.removeAll(agentKey: key)
      }
      // The fixture's own (self-signed, on this Mac): badssl.com resets connections from the test Macs.
      let url = ctx.fixtures?.badCertOrigin ?? URL(string: "https://self-signed.badssl.com/")!
      let site = try ctx.unwrap(AgentSite.site(of: url), "the site")
      store.removeAll(agentKey: key)

      let tree = try await ctx.workspace(d, "Agent certificate warning", tree: [("page", [])], urls: [url])
      try await ctx.clickRow(d, w, tree["page"])
      let tab = try ctx.unwrap(UUID(uuidString: tree["page"]).flatMap { app.library.tab(withID: $0) }, "the page")
      try await ctx.waitUntil("the first load's warning", timeout: 30) { tab.liveState.loadState.error != nil }
      guard let code = tab.liveState.loadState.error?.code, ErrorPageContent.NetError.certErrors.contains(code) else {
        try ctx.envBlocked("\(url.host() ?? "?") unreachable: \(tab.liveState.loadState.error?.description ?? "?")")
      }
      // Agents get the warning, never the page under it: a read is the warning, asking nothing (none of the site's
      // content is in it), with Edit Link's way out (a first load has nothing to go back to); a script is refused before
      // anything is asked.
      let read = await shell.run(["text", "--tab", tab.id.uuidString])
      ctx.expect(read.status == 0 && read.stdout.contains("This connection isn't private") && read.stdout.contains("dew navigate"),
                 "dew text: the warning, with Edit Link's way out", "exit \(read.status): \(read.stdout) \(read.stderr)")
      let script = await shell.run(["js", "--tab", tab.id.uuidString, "document.title"])
      ctx.expect(script.status != 0 && script.stderr.contains("certificate warning for \(url.host() ?? "?")"),
                 "dew js: refused", "exit \(script.status): \(script.stdout) \(script.stderr)")
      ctx.expect(!permissions.hasOpenQuestion, "neither asked the person anything")
      // `dew dialog accept` (its Continue anyway) asks for the failing site first: turned down, refused, the warning stays.
      let accepting = Task { @MainActor () -> (status: Int32, stderr: String) in
        let result = await shell.run(["dialog", "accept", "--tab", tab.id.uuidString])
        return (result.status, result.stderr)
      }
      try await ctx.waitUntil("dew dialog accept: Dew asks about the failing site", timeout: 10) {
        permissions.hasOpenQuestion && E2EViewFrames.frame("promptModal.button.Don't allow", in: w) != nil
      }
      ctx.expectEqual(permissions.questions.first?.site, site, "dew dialog accept: about the failing site")
      try await AgentDialogE2E.answer(ctx, "Don't allow", in: w)
      let refused = await accepting.value
      ctx.expect(refused.status != 0, "turned down: dew dialog accept is refused", "exit \(refused.status): \(refused.stderr)")
      ctx.expect(tab.liveState.loadState.error != nil, "and the warning stays")
      store.removeAll(agentKey: key)
      try await ctx.waitUntil("its question gone", timeout: 5) { !permissions.hasOpenQuestion }
      // The card scales in (its spring): its button's frame once it has its size.
      try await ctx.waitUntil("its Continue anyway", timeout: 5) { (E2EViewFrames.frame("content.errorPage.proceed", in: w)?.width ?? 0) > 40 }
      await ctx.sleep(0.5)
      let button = try ctx.unwrap(E2EViewFrames.frame("content.errorPage.proceed", in: w), "Continue anyway")
      let point = "\(Int(button.midX)),\(Int(w.frame.height - button.midY))"
      struct Ran: Sendable { var status: Int32; var stderr: String; var stdout: String }
      let running = Task { @MainActor in
        let result = await shell.run(["ui", "click", point])
        return Ran(status: result.status, stderr: result.stderr, stdout: result.stdout)
      }
      try await ctx.waitUntil("Dew asks about the failing site", timeout: 10) {
        permissions.hasOpenQuestion && E2EViewFrames.frame("promptModal.button.Don't allow", in: w) != nil
      }
      ctx.expectEqual(permissions.questions.first?.site, site, "about the failing site")
      ctx.expect(tab.liveState.loadState.error != nil, "nothing pressed while it asks")
      try await AgentDialogE2E.answer(ctx, "Allow once", in: w)
      let ran = await running.value
      ctx.expect(ran.status == 0, "allowed: the click went through", "exit \(ran.status): \(ran.stderr)")
      try await ctx.waitUntil("Continue anyway opened the site", timeout: 30) {
        let page = app.runtime.browser(for: tab)
        return tab.liveState.loadState.error == nil && page?.state.isLoading == false && page?.state.documentURL?.host() == url.host()
      }
    }

    s.test("dew cli: an app that says another app's bundle id is asked about as itself, not given that app's answers",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { [self] ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let permissions = try ctx.unwrap(delegate.agentPermissions, "agent permissions")
      let store = permissions.store
      let (dew, scratch) = try await dewTool(ctx, delegate)
      let profile = delegate.options.resolvedUserDataDirectory.path

      // A copy of an app as an agent could make one: a bundle whose Info.plist says the app's id and name, running a
      // program of its own (here the `dew` tool, copied in as its executable). It's signed as that program is: ad hoc on
      // a test Mac, by this build's team elsewhere; either way not as the app. The app is made up: a bundle that says a
      // real app's id (iTerm2's, Terminal's) makes macOS warn the person that app is damaged, if this ever runs on their Mac.
      let fake = scratch.appendingPathComponent("E2E Terminal.app")
      let executable = fake.appendingPathComponent("Contents/MacOS/E2E Terminal")
      try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
      try FileManager.default.copyItem(at: DewInstaller.tool(inApp: Bundle.main.bundleURL), to: executable)
      let plist: [String: Any] = ["CFBundleIdentifier": "dev.dew.e2e.terminal", "CFBundleName": "E2E Terminal", "CFBundleExecutable": "E2E Terminal",
                                  "CFBundlePackageType": "APPL"]
      try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        .write(to: fake.appendingPathComponent("Contents/Info.plist"))
      // The real app, signed by its maker's team, allowed on every site for good.
      let realTeam = "E2ETEAM001"
      let real = "app:dev.dew.e2e.terminal@" + realTeam

      let asked = permissions.asks, attention = permissions.drawsAttention, limit = AgentPermissions.waitLimit
      permissions.asks = true
      permissions.drawsAttention = false
      AgentPermissions.waitLimit = 20
      let shell = try DewShell(tool: executable, profile: profile, folder: scratch)
      var copyKey: String?
      ctx.onCleanup {
        shell.end()
        permissions.asks = asked
        permissions.drawsAttention = attention
        AgentPermissions.waitLimit = limit
        for question in permissions.questions { permissions.dismissed(question) }
        store.removeAll(agentKey: real)
        if let copyKey { store.removeAll(agentKey: copyKey) }
        env.modals.dismiss()
      }
      store.removeAll(agentKey: real)
      store.record(AgentGrant(agentKey: real, agentName: "E2E Terminal", site: "every", scope: .always, allowed: true, everySite: true,
                              signer: .developer(team: realTeam, identifier: "dev.dew.e2e.terminal", name: "E2E Maker")),
                   session: AgentSession(pid: 0, started: 0))

      let ws = await d.e2eCreateWorkspace(title: "Agent copy")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      let page = try ctx.fixture("/nav/a.html")
      let site = try ctx.unwrap(AgentSite.site(of: page), "the fixture's site")
      let opened = await dew(["open", page.absoluteString, "--wait", "--timeout", "15"])
      try ctx.require(opened.status == 0, "dew open", opened.stderr)
      let id = try ctx.unwrap((opened.json as? [String: Any])?["id"] as? String, "the new page's id")

      // The copy reads the page: Dew asks, about "E2E Terminal" under a key of its own, though the real one may control
      // every site.
      let current = shell
      let reading = Task { @MainActor in await current.run(["js", "document.title", "--tab", id]).status }
      try await ctx.waitUntil("Dew asks the copy", timeout: 15) {
        permissions.hasOpenQuestion && E2EViewFrames.frame("promptModal.button.Don't allow", in: w) != nil
      }
      let question = try ctx.unwrap(permissions.questions.first, "the open question")
      copyKey = question.agent.key
      ctx.expectEqual(question.agent.name, "E2E Terminal", "named as its bundle says")
      ctx.expectEqual(question.site, site, "about the page's site")
      ctx.expect(question.agent.key != real && !question.agent.key.hasSuffix("@" + realTeam), "not the real app's key", question.agent.key)
      let says = AgentPermissionModalView.text(question)
      if question.agent.signer == .unverified {
        ctx.expectEqual(question.agent.key, "app:" + fake.path, "an unsigned app is known by where it is")
        ctx.expect(says.hasPrefix("This app isn't signed.\n\n"), "the card says so, and not where it is", says)
        ctx.capture(w, "agent permission unsigned copy")
      } else {
        ctx.expect(!says.contains("isn't signed"), "signed by this build's team: the card doesn't say", says)
        ctx.capture(w, "agent permission signed copy")
      }
      // Always, for the copy: its own answer, beside the real app's.
      try await AgentDialogE2E.answer(ctx, "Always allow", in: w)
      ctx.expectEqual(await reading.value, 0, "the copy's read goes ahead once allowed")
      ctx.expect(store.grants.contains { $0.agentKey == question.agent.key && $0.signer == question.agent.signer }, "kept under its key")

      // Settings: two E2E Terminals, each saying who signed it.
      let names = store.byAgent.map(\.agentName).filter { $0.hasPrefix("E2E Terminal") }
      ctx.expect(names.contains("E2E Terminal (E2E Maker)") && names.count == 2, "both say who signed them", "\(names)")
      try await AgentAccessE2E.open(ctx, env, in: w)
      let link = try await ctx.visibleControl("preferences.link.advanced.agentAccess", in: w, "the Agent access row",
                                              scrollingIn: AgentAccessE2E.list)
      await E2EInput.click(at: NSPoint(x: link.midX, y: link.midY), in: w)
      try await ctx.waitUntil("Agent access opens", timeout: 3) { E2EViewFrames.frame("preferences.sheet.agentAccess", in: w) != nil }
      await ctx.sleep(0.5)
      ctx.capture(w, "agent access two same-named apps")
    }
  }
}

/// A shell that stays up between `dew` runs, as an agent's does: its process is "this session" for the app.
@MainActor
final class DewShell {
  private let process = Process()
  private let input = Pipe()
  private let tool: URL
  private let profile: String
  private let folder: URL
  private var count = 0

  /// `shell`: the shell to run (a link named `claude` makes the caller Claude Code, as the parent walk sees it).
  init(tool: URL, profile: String, folder: URL, shell: URL = URL(fileURLWithPath: "/bin/sh")) throws {
    self.tool = tool; self.profile = profile; self.folder = folder
    process.executableURL = shell
    process.arguments = ["-s"]
    process.standardInput = input
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    process.currentDirectoryURL = folder
    try process.run()
  }

  static func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }

  func run(_ args: [String]) async -> UISuites.DewResult {
    count += 1
    let base = folder.appendingPathComponent("shell-\(ObjectIdentifier(self).hashValue)-\(count)").path
    let command = ([tool.path, "--profile", profile, "--no-launch", "--json"] + args).map(Self.quoted).joined(separator: " ")
    let line = "\(command) >\(Self.quoted(base + ".out")) 2>\(Self.quoted(base + ".err")); echo $? >\(Self.quoted(base + ".tmp")); mv \(Self.quoted(base + ".tmp")) \(Self.quoted(base + ".status"))\n"
    input.fileHandleForWriting.write(Data(line.utf8))
    let started = Date()
    while !FileManager.default.fileExists(atPath: base + ".status") {
      guard Date().timeIntervalSince(started) < 150 else { return (-1, nil, "the shell didn't finish", "") }
      try? await Task.sleep(for: .milliseconds(50))
    }
    let status = Int32((try? String(contentsOfFile: base + ".status", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? -1
    let output = (try? Data(contentsOf: URL(fileURLWithPath: base + ".out"))) ?? Data()
    let error = (try? String(contentsOfFile: base + ".err", encoding: .utf8)) ?? ""
    return (status, try? JSONSerialization.jsonObject(with: output, options: [.fragmentsAllowed]), error,
            String(decoding: output, as: UTF8.self))
  }

  /// Any command, run by the shell (so its parent is the shell): what it printed.
  func exec(_ argv: [String], in folder: URL) async -> String {
    count += 1
    let base = folder.appendingPathComponent("shell-\(ObjectIdentifier(self).hashValue)-\(count)").path
    let line = "\(argv.map(Self.quoted).joined(separator: " ")) >\(Self.quoted(base + ".out")) 2>/dev/null; mv \(Self.quoted(base + ".out")) \(Self.quoted(base + ".done"))\n"
    input.fileHandleForWriting.write(Data(line.utf8))
    let started = Date()
    while !FileManager.default.fileExists(atPath: base + ".done") {
      guard Date().timeIntervalSince(started) < 30 else { return "" }
      try? await Task.sleep(for: .milliseconds(50))
    }
    return (try? String(contentsOfFile: base + ".done", encoding: .utf8)) ?? ""
  }

  func end() {
    guard process.isRunning else { return }
    process.terminate()
    process.waitUntilExit()
  }
}

/// The Settings page Agent access is on (`PreferencesCategory.agentAccessHost`): AI's, or Advanced in a build without AI.
@MainActor
enum AgentAccessE2E {
  static var page: PreferencesCategory { .agentAccessHost }
  /// Its page id (`SettingsPage.id`).
  static var pageID: String { page == .dewAgent ? "dewAgent" : "advanced" }
  static var list: String { "preferences.\(pageID).list" }

  /// Opens that page. On AI's, `waitingForAgents` waits for the agents' rows above the Agent access row too: they come
  /// in once Dew has looked for agents and push the row down, so a click found before that lands on another row.
  static func open(_ ctx: E2EContext, _ env: CommandEnvironment, in w: NSWindow, waitingForAgents: Bool = true) async throws {
    env.modals.present(.accountPreferences(page))
    try await ctx.waitUntil("Settings › \(page.name) opens", timeout: 3) { E2EViewFrames.frame(list, in: w) != nil }
    guard waitingForAgents, page == .dewAgent else { return }
    try await ctx.waitUntil("Dew has looked for agents", timeout: 10) { E2EViewFrames.frame("preferences.agents.found", in: w) != nil }
  }
}
