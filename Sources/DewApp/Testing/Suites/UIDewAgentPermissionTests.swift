#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// What a run in the background gives back (its JSON as text: a `Task`'s value must be Sendable).
private struct RanWithText: Sendable { var status: Int32; var stderr: String; var text: String? }

private struct RanStatus: Sendable { var status: Int32; var stderr: String }

/// A run in the background: what it gave back (a `Task`'s value must be Sendable).
private struct RanWithOutput: Sendable { var status: Int32; var stderr: String; var stdout: String }

/// Per-agent, per-site permission for `dew` (`AgentPermissions`): the real tool, run from a shell that
/// stays up between commands (dew ← sh ← Dew), so the shell is "this session". The first command that reads a page asks
/// in the window, with Dew in the background; Don't allow, Allow once, Allow (this session), a late Always, every
/// site, and Remove in Settings each do what they say, and `dew` can't answer its own question. A site's tools (`dew
/// tools`) are asked about on their own.
extension UISuites {
  /// The short ids of agent `key`'s live sessions, set by the agents' tests' provider; nil in a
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
      // Room for the box at the top right to slide in and wait out its double-click guard before a list opens and a row
      // answers: 4 s ran out mid-answer.
      AgentPermissions.waitLimit = 10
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
      ctx.expect(DewCommands.isPageView(pageView), "the engine's page view is recognized", NSStringFromClass(type(of: pageView)))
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
      @MainActor func read() -> Task<RanWithText, Never> {
        let current = shell
        return Task { @MainActor in
          let result = await current.run(["js", "document.title", "--tab", id])
          return RanWithText(status: result.status, stderr: result.stderr, text: result.json as? String)
        }
      }

      // 1. The first read asks; dew can't answer it; Don't allow refuses this command and the session's next.
      var running = read()
      let first = try await question("the first read")
      ctx.expectEqual(first.site, site, "about the page's site")
      ctx.expectEqual(first.agent.key, key, "for the caller the app found")
      // Dew itself is the caller: an ad hoc build (a test Mac's) is known by where it is, and the card says Dew can't tell
      // who made it; a build a team signed says nothing about who made it.
      let says = AgentPermissionModalView.text(first)
      if key.hasPrefix("app:/") {
        ctx.expect(says.hasPrefix(AgentPermissionModalView.unknownMakerText + "\n\n"), "an unsigned app's card says so", says)
        ctx.expectEqual(AgentPermissionModalView.unknownMakerText, "Dew can't tell who made this app.", "in words anyone reads")
      } else {
        ctx.expect(!says.contains("who made"), "a signed app's card says nothing about it", says)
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

      // 4. An agent: a script named claude that an interpreter runs is Claude Code to the parent walk, a session of its own,
      // known by where the script is (no team signed it: Dew can't confirm it's Claude Code). Nobody answers: exit 8, and
      // the question stays; a late Always holds, in its next session too.
      let agentFolder = scratch.appendingPathComponent("agent", isDirectory: true)
      try FileManager.default.createDirectory(at: agentFolder, withIntermediateDirectories: true)
      let claude = try DewShell.scriptShell(named: "claude", in: agentFolder)
      let agentKey = try ctx.unwrap(KnownAgent.key(ofCommand: "claude-code", place: claude.script.resolvingSymlinksInPath().path),
                                    "Claude Code's key at the script's place")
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
      ctx.expectEqual(agentQuestion.agent.key, agentKey, "the caller is Claude Code, known by its script's place")
      ctx.expectEqual(agentQuestion.agent.name, "Claude Code", "by name")
      ctx.expectEqual(agentQuestion.agent.sessionKind, .own, "its own process is the session")
      ctx.expect(agentQuestion.agent.isUnverifiedAgent, "not signed by Claude Code's team")
      ctx.expect(agentQuestion.allowsEverySite, "and it's offered every site too")
      let agentSays = AgentPermissionModalView.text(agentQuestion)
      ctx.expect(agentSays.hasPrefix("Dew can't confirm this is Claude Code: it runs from "), "and its card says so", agentSays)
      ctx.capture(w, "agent permission unconfirmed agent")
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

      // 5b. Every site for it too. For this session: its own process, on another site, and not its next session. Always:
      // its Always row only chooses Always (the card then says what Always lets in), its main button grants it, it holds
      // in its next session, Settings lists it as not confirmed, and Remove asks again.
      store.removeAll(agentKey: agentKey)
      var otherURL = try ctx.unwrap(URLComponents(url: page, resolvingAgainstBaseURL: false), "the fixture's address")
      otherURL.host = "localhost"
      let other = try ctx.unwrap(otherURL.url, "the page on another site")
      let otherOpened = await shell.run(["open", other.absoluteString, "--workspace", ws, "--wait", "--timeout", "15"])
      try ctx.require(otherOpened.status == 0, "dew open on another site", otherOpened.stderr)
      let otherID = try ctx.unwrap((otherOpened.json as? [String: Any])?["id"] as? String, "the other page's id")
      ctx.expect(AgentSite.site(of: other) != site, "another site", other.absoluteString)
      running = read()
      _ = try await question("Claude Code, every site this session")
      try await press("Allow every site")
      ctx.expectEqual(await running.value.status, 0, "allowed on every site for this session")
      ctx.expect(store.grants.contains { $0.agentKey == agentKey && $0.everySite && $0.scope != .always }, "kept for this session, on every site")
      ctx.expectEqual(await shell.run(["text", "--tab", otherID]).status, 0, "another site, without asking")
      ctx.expect(!permissions.hasOpenQuestion, "nothing asked")
      shell.end()
      shell = try DewShell(tool: tool, profile: profile, folder: scratch, shell: claude)
      let nextRun = Task { @MainActor [shell] in await shell.run(["text", "--tab", otherID]).status }
      _ = try await question("Claude Code's next session, after every site for one session")
      ctx.expect(E2EViewFrames.frame("promptModal.button.\(AgentPermissionModalView.allowTitle(.always, everySite: true))", in: w) == nil,
                 "Always isn't chosen yet")
      /// The Always step on the open card (`card` names it). Fast presses right after a step change grant nothing:
      /// `doubleClickAlways`, a double-click on the list's Always row, whose second press lands where the row was, on
      /// whatever is there then; `quickClickAlways`, a pick of the Always row followed at once by a press on the main
      /// button the step brings. A moment later that button grants Always.
      let alwaysTitles = [AgentPermissionModalView.allowTitle(.always, everySite: true), AgentPermissionModalView.allowTitle(.always, everySite: false)]
      let allowEvery = AgentPermissionModalView.allowTitle(.session, everySite: true)
      @MainActor func alwaysMain() -> String? { alwaysTitles.first { E2EViewFrames.frame("promptModal.button.\($0)", in: w) != nil } }
      @MainActor func noAlways(_ card: String, _ what: String) {
        ctx.expect(!store.grants.contains { $0.agentKey == agentKey && $0.scope == .always }, "\(card): \(what) grants nothing")
      }
      /// Every site chosen first. Whether the card stayed: a second press beside a centered card closes it (Don't allow).
      @MainActor func doubleClickAlways(_ card: String) async throws -> Bool {
        try await AgentDialogE2E.pickEverySite(ctx, w)
        let second = try await AgentDialogE2E.doubleClick(ctx, w, control: "promptModal.button.\(allowEvery).more",
                                                          row: "promptModal.button.\(allowEvery).list.2")
        noAlways(card, "a double-click on the Always row")
        guard permissions.hasOpenQuestion else {
          ctx.log("\(card): the double-click's second press at \(second) closed the card")
          return false
        }
        let title = try ctx.unwrap(alwaysMain(), "\(card): the Always step")
        let button = try ctx.unwrap(E2EViewFrames.frame("promptModal.button.\(title)", in: w), "\(card): its main button")
        ctx.log("\(card): the double-click's second press at \(second); the main button at \(button), \(button.contains(second) ? "under it" : "not under it")")
        // Back to this session (the Always step's list: Always ticked, a line, this session).
        await AgentDialogE2E.pastStepGuard(ctx)
        try await AgentDialogE2E.pick(ctx, w, control: "promptModal.button.\(title).more", row: "promptModal.button.\(title).list.2")
        try await ctx.waitUntil("\(card): back to this session", timeout: 3) { alwaysMain() == nil }
        await AgentDialogE2E.pastStepGuard(ctx)
        return true
      }
      /// Every site already chosen. Returns the Always step's main button.
      @MainActor func quickClickAlways(_ card: String) async throws -> String {
        let onButton = try await AgentDialogE2E.doubleClick(ctx, w, control: "promptModal.button.\(allowEvery).more",
                                                            row: "promptModal.button.\(allowEvery).list.2") {
          alwaysMain().flatMap { E2EViewFrames.frame("promptModal.button.\($0)", in: w) }.map { NSPoint(x: $0.midX, y: $0.midY) }
        }
        let title = try ctx.unwrap(alwaysMain(), "\(card): the Always step, after a press on its main button")
        ctx.expect(E2EViewFrames.frame("promptModal.button.\(title)", in: w)?.contains(onButton) == true, "\(card): the second press was on the main button")
        noAlways(card, "a press on the main button right after choosing Always")
        ctx.expect(permissions.hasOpenQuestion, "\(card): and the question stays open")
        await AgentDialogE2E.pastStepGuard(ctx)
        return title
      }
      ctx.expect(try await doubleClickAlways("corner"), "corner: the card stays")
      let cornerAlways = try await quickClickAlways("corner")
      ctx.expectEqual(cornerAlways, "Always allow every site", "the box at the top right says every site on its button")
      try await press(cornerAlways)
      ctx.expectEqual(await nextRun.value, 0, "allowed Always on every site")
      ctx.expect(store.grants.contains { $0.agentKey == agentKey && $0.everySite && $0.scope == .always }, "kept as Always, on every site")
      shell.end()
      shell = try DewShell(tool: tool, profile: profile, folder: scratch, shell: claude)
      ctx.expectEqual(await shell.run(["text", "--tab", otherID]).status, 0, "Always on every site: another session too")
      ctx.expect(!permissions.hasOpenQuestion, "without asking")
      try await openAgentAccess()
      let everyRow = "preferences.row.agentGrant.\(agentKey).everySite"
      try await ctx.waitUntil("Settings lists it", timeout: 3) { E2EViewFrames.frame(everyRow, in: w) != nil }
      let everyRowText = try ctx.unwrap(AgentAccessText.rows(store.grants).first { $0.agentKey == agentKey && $0.everySite }, "its row")
      ctx.expect(AgentAccessText.subtitle(everyRowText, showingAgent: false).hasSuffix("Not confirmed"), "as not confirmed",
                 AgentAccessText.subtitle(everyRowText, showingAgent: false))
      ctx.capture(w, "agent access unconfirmed every site")
      try await pickAndRemove("agentGrant.\(agentKey).everySite", "every site, Always")
      try await ctx.waitUntil("every site went", timeout: 3) { !store.grants.contains { $0.agentKey == agentKey && $0.everySite } }
      env.modals.dismiss()
      running = Task { @MainActor [shell] in
        let r = await shell.run(["text", "--tab", otherID])
        return RanWithText(status: r.status, stderr: r.stderr, text: nil)
      }
      _ = try await question("after removing every site, Always")
      try await press("Don't allow")
      ctx.expectEqual(await running.value.status, DewCommands.notAllowedCode, "asked again, and refused")
      store.removeAll(agentKey: agentKey)

      // 5c. The same on the card centered over the window (where the window draws no corner): fast presses after the
      // Always step grant nothing, and its main button, clicked, grants Always on every site.
      let hadCorner = ModalPresenter.hasCorner
      ModalPresenter.hasCorner = false
      defer { ModalPresenter.hasCorner = hadCorner }
      running = Task { @MainActor [shell] in
        let r = await shell.run(["text", "--tab", otherID])
        return RanWithText(status: r.status, stderr: r.stderr, text: nil)
      }
      _ = try await question("the centered card")
      ctx.expect(E2EViewFrames.frame("agentPermission.scope", in: w) != nil, "the centered card has its Where dropdown")
      if !(try await doubleClickAlways("centered")) {
        // Its list hangs below the card, so the second press fell beside it, which closes a centered card: Don't allow.
        ctx.expectEqual(await running.value.status, DewCommands.notAllowedCode, "centered: closed by a press beside it, refused")
        running = Task { @MainActor [shell] in
          let r = await shell.run(["text", "--tab", otherID])
          return RanWithText(status: r.status, stderr: r.stderr, text: nil)
        }
        _ = try await question("the centered card again")
        try await AgentDialogE2E.pickEverySite(ctx, w)
      }
      let centeredAlways = try await quickClickAlways("centered")
      ctx.expectEqual(centeredAlways, "Always allow", "beside the Where dropdown, Always allow")
      let allowButton = try await ctx.visibleControl("promptModal.button.\(centeredAlways)", in: w, centeredAlways)
      await E2EInput.click(at: NSPoint(x: allowButton.midX, y: allowButton.midY), in: w)
      ctx.expectEqual(await running.value.status, 0, "the centered card's main button grants it")
      ctx.expect(store.grants.contains { $0.agentKey == agentKey && $0.everySite && $0.scope == .always }, "kept as Always, on every site")
      store.removeAll(agentKey: agentKey)
      ModalPresenter.hasCorner = hadCorner

      // 6. Every site, for a caller it's offered to (the app, Dew itself here): chosen on the question, another site doesn't
      // ask; removing it in Settings asks again.
      let file = scratch.appendingPathComponent("every-site.html")
      try Data("<title>Every site</title><p>files</p>".utf8).write(to: file)
      // In the person's workspace: a page in an agent run's own thread in Agents is that run's alone, and the next
      // shell below is another run.
      let fileOpened = await shell.run(["open", file.absoluteString, "--workspace", ws, "--wait", "--timeout", "15"])
      try ctx.require(fileOpened.status == 0, "dew open a file", fileOpened.stderr)
      let fileID = try ctx.unwrap((fileOpened.json as? [String: Any])?["id"] as? String, "the file page's id")
      // A file on this Mac is an outside agent's own to open: Claude Code's `dew` doesn't read its page, and nothing is asked.
      let fileText = await shell.run(["text", "--tab", fileID])
      ctx.expect(fileText.status == DewCommands.notAllowedCode && fileText.stderr.contains("files on this Mac"),
                 "an agent doesn't read a file page", fileText.stderr)
      ctx.expect(!permissions.hasOpenQuestion, "and nothing is asked about it")
      shell.end()
      shell = try DewShell(tool: tool, profile: profile, folder: scratch)
      let everyKey = key
      running = read()
      _ = try await question("before every site")
      ctx.expect(E2EViewFrames.frame("promptModal.button.Allow this session", in: w) != nil, "this site, this session, first")
      ctx.expect(try await AgentDialogE2E.listHasRow(ctx, w, list: "promptModal.button.Allow this session.list", 3),
                 "this session, Allow once, a line and Always allow in its list, for this site")
      try await AgentDialogE2E.pickEverySite(ctx, w)
      try await ctx.waitUntil("the answer goes for every site", timeout: 3) {
        E2EViewFrames.frame("promptModal.button.Allow this session", in: w) == nil
      }
      // A box at the window's top right ends its list with where it applies (a line, "Where", this site, every site):
      // without Allow once, its every-site list has 7 rows (0 to 6); a chat's card's list, 3 (0 to 2).
      let pastLast = E2EViewFrames.frame("agentPermission.scope", in: w) != nil ? 3 : 7
      ctx.expect(!(try await AgentDialogE2E.listHasRow(ctx, w, list: "promptModal.button.Allow every site.list", pastLast)),
                 "no Allow once for every site: its list has this session, a line and Always allow every site")
      ctx.expect(!store.grants.contains { $0.agentKey == everyKey && $0.everySite }, "choosing Every site grants nothing by itself")
      ctx.expect(E2EViewFrames.frame("promptModal.button.Allow every site", in: w) != nil, "the main button says every site")
      ctx.capture(w, "agent permission every site")
      // Its buttons say every site.
      try await press("Always allow every site")
      ctx.expectEqual(await running.value.status, 0, "allowed on every site")
      ctx.expect(store.grants.contains { $0.agentKey == everyKey && $0.everySite }, "kept as every site")
      ctx.expectEqual(await shell.run(["text", "--tab", fileID]).status, 0, "another site")
      ctx.expect(!permissions.hasOpenQuestion, "without asking")
      // Another agent's answers beside the app's (put there for the test), so the page shows two agents. Choosing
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
        E2EViewFrames.frame("preferences.row.agentGrant.\(everyKey).everySite", in: w) == nil
          && E2EViewFrames.frame("preferences.row.agentGrant.\(otherKey).github.com", in: w) != nil
      }
      ctx.capture(w, "agent access codex")
      try await click("preferences.button.agentAccess.remove", "Remove Codex's answers")
      try await ctx.waitUntil("Codex's answers went", timeout: 3) { !store.grants.contains { $0.agentKey == otherKey } }
      ctx.expect(store.grants.contains { $0.agentKey == everyKey && $0.everySite }, "the app's answer stays")
      try await pickAndRemove("agentGrant.\(everyKey).everySite", "every site")
      try await ctx.waitUntil("every site went", timeout: 3) { !store.grants.contains { $0.agentKey == everyKey && $0.everySite } }
      env.modals.dismiss()
      let fileRead = Task { @MainActor [shell] in await shell.run(["text", "--tab", fileID]).status }
      let again = try await question("after removing every site")
      ctx.expectEqual(again.site, "files", "about the file's site")
      try await press("Don't allow")
      ctx.expectEqual(await fileRead.value, DewCommands.notAllowedCode, "asked again, and refused")
    }

    s.test("dew cli: an agent's permission card asks its question, says what Dew can't confirm, and shows what Always lets in before it's chosen",
           timeout: 300, requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try await PixelScreen.moveToTwoX(w, ctx)
      let savedScheme = app.preferences.colorScheme
      let hadCorner = ModalPresenter.hasCorner
      defer {
        app.colorScheme = savedScheme
        ModalPresenter.hasCorner = hadCorner
      }
      // Claude Code from npm under Homebrew (not signed by its team), and Codex signed by its own.
      let path = "/opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/cli.js"
      let unconfirmed = AgentIdentity(name: "Claude Code", key: "cmd:claude-code@\(path)", kind: .agent, session: UISuites.thisProcess())
      let confirmed = AgentIdentity(name: "Codex", key: "cmd:codex@2DC432GLL2", kind: .agent, session: UISuites.thisProcess())
      ctx.expect(unconfirmed.isUnverifiedAgent && !confirmed.isUnverifiedAgent, "Dew can't confirm the first, and can the second")
      let ask = AgentQuestion(agent: unconfirmed, site: "github.com")
      let codexAsk = AgentQuestion(agent: confirmed, site: "github.com")
      typealias Words = AgentPermissionModalView

      // What each state says, as the cards draw it.
      ctx.expectEqual(Words.question(ask), "Let Claude Code control github.com?", "the question, this site")
      ctx.expectEqual(Words.question(ask, everySite: true), "Let Claude Code control every site?", "every site")
      ctx.expectEqual(Words.question(ask, everySite: true, always: true), "Always let Claude Code control every site?", "the Always step")
      ctx.expectEqual(Words.question(codexAsk, everySite: true, always: true), "Let Codex control every site?", "no Always step for an agent Dew confirms")
      ctx.expectEqual(Words.warnings(ask, everySite: false, always: false), ["Dew can't confirm this is Claude Code."], "its red line")
      ctx.expectEqual(Words.warnings(ask, everySite: true, always: true),
                      ["Dew can't confirm this is Claude Code. Anything run from this path later can control every site, and Dew won't ask."],
                      "what Always lets in, only once it's chosen")
      ctx.expectEqual(Words.warnings(codexAsk, everySite: true, always: false), [], "none for Codex")
      ctx.expectEqual(Words.identifies(unconfirmed), path, "the box holds the path it runs from")
      ctx.expectEqual(Words.identifies(confirmed), nil, "and Codex has none")
      let plainIcon: Bool = { if case .symbol = Words.icon(unconfirmed) { return true }; return false }()
      ctx.expect(plainIcon, "an agent Dew can't confirm doesn't get the agent's own mark")
      ctx.expectEqual(Words.fact(ask, everySite: true, always: false), "Only until Claude Code quits.", "every site for this session lasts")
      // A program in a terminal tab: its session is the tab's shell, which outlives it, so no "until it quits".
      let inTab = AgentIdentity(name: "iTerm2", key: "app:com.googlecode.iterm2@H7Q2KZ9WPL", kind: .app, session: UISuites.thisProcess(),
                                sessionKind: .started, bundleIdentifier: "com.googlecode.iterm2")
      let tabAsk = AgentQuestion(agent: inTab, site: "github.com")
      ctx.expect(tabAsk.allowsEverySite, "a program in a tab is offered every site")
      ctx.expectEqual(Words.fact(tabAsk, everySite: true, always: false), nil, "and isn't told when its session ends")
      for (state, words) in [("this site", Words.footnote(ask, everySite: false)), ("every site", Words.footnote(ask, everySite: true)),
                             ("fact, every site", Words.fact(ask, everySite: true, always: false) ?? ""),
                             ("fact, Always", Words.fact(ask, everySite: true, always: true) ?? "")] {
        ctx.log("words \(state): \(words)")
      }

      @MainActor func both(_ name: String) async {
        for scheme in [ColorSchemeSetting.light, .dark] {
          app.colorScheme = scheme
          await ctx.sleep(1.2)
          ctx.capture(w, "\(name) \(scheme.rawValue)")
        }
      }
      let allowSession = Words.allowTitle(.session, everySite: false), allowEvery = Words.allowTitle(.session, everySite: true)
      // Always's main button: "Always allow every site" in the box at the top right, "Always allow" beside a Where dropdown
      // (the centered and chat cards), so their buttons stay on one row.
      let always = Words.allowTitle(.always, everySite: true), alwaysBeside = Words.allowTitle(.always, everySite: false)
      // The Always step: the Always row of the main answer's list (this session, a line, Always) chooses it.
      @MainActor func chooseAlways(in window: NSWindow, beside: Bool = false) async throws {
        try await AgentDialogE2E.pick(ctx, window, control: "promptModal.button.\(allowEvery).more", row: "promptModal.button.\(allowEvery).list.2")
        let main = beside ? alwaysBeside : always
        try await ctx.waitUntil("its main button grants Always: \(main)", timeout: 3) { E2EViewFrames.frame("promptModal.button.\(main)", in: window) != nil }
      }
      @MainActor func close(_ modal: ModalPresenter.Modal) async {
        app.modals.remove(id: modal.id)
        ModalPresenter.answerDefault(modal)
        await ctx.sleep(0.6)
      }

      // 1. The box at the window's top right.
      ModalPresenter.hasCorner = hadCorner
      let corner = ModalPresenter.Modal.agentPermission(ask)
      app.modals.present(corner)
      ctx.expect(app.modals.isInCorner(corner), "1: Claude Code's ask is in the corner")
      try await ctx.waitUntil("1: its main button shows", timeout: 5) { E2EViewFrames.frame("promptModal.button.\(allowSession)", in: w) != nil }
      await AgentDialogE2E.pastCornerGuard(ctx)
      await both("corner 1 unconfirmed this site")
      try await AgentDialogE2E.pickEverySite(ctx, w)
      await both("corner 2 unconfirmed every site")
      try await chooseAlways(in: w)
      await both("corner 3 unconfirmed always step")
      try await AgentDialogE2E.captureOpen(ctx, w, control: "promptModal.button.\(always).more", list: "promptModal.button.\(always).list.0",
                                           "corner 4 unconfirmed always step list")
      await close(corner)
      let codexCorner = ModalPresenter.Modal.agentPermission(codexAsk)
      app.modals.present(codexCorner)
      try await ctx.waitUntil("1: Codex's main button shows", timeout: 5) { E2EViewFrames.frame("promptModal.button.\(allowSession)", in: w) != nil }
      await AgentDialogE2E.pastCornerGuard(ctx)
      await both("corner 5 confirmed this site")
      try await AgentDialogE2E.pickEverySite(ctx, w)
      await both("corner 6 confirmed every site")
      await close(codexCorner)

      // 2. The card centered over the window (where the window draws no corner).
      ModalPresenter.hasCorner = false
      let centered = ModalPresenter.Modal.agentPermission(AgentQuestion(agent: unconfirmed, site: "github.com"))
      app.modals.present(centered)
      try await ctx.waitUntil("2: the centered card shows", timeout: 5) { E2EViewFrames.frame("promptModal.button.\(allowSession)", in: w) != nil }
      await ctx.sleep(0.6)
      await both("modal 1 unconfirmed this site")
      try await AgentDialogE2E.pickEverySite(ctx, w)
      await both("modal 2 unconfirmed every site")
      try await chooseAlways(in: w, beside: true)
      await both("modal 3 unconfirmed always step")
      await close(centered)
      let codexCentered = ModalPresenter.Modal.agentPermission(AgentQuestion(agent: confirmed, site: "github.com"))
      app.modals.present(codexCentered)
      try await ctx.waitUntil("2: Codex's centered card shows", timeout: 5) { E2EViewFrames.frame("promptModal.button.\(allowSession)", in: w) != nil }
      await ctx.sleep(0.6)
      await both("modal 4 confirmed this site")
      await close(codexCentered)
      // Codex doing Claude Code's work: whose task it is, on the centered card and in the corner, and never every site.
      @MainActor func notice() -> String? {
        // The tag is a probe inside the tagged view: the words are its superview's.
        guard let view = E2EViewFrames.tagged("agentDialog.notice", in: w)?.view else { return nil }
        let words = [view, view.superview].compactMap { $0 }
        return words.lazy.compactMap { ($0 as? CornerText)?.label.stringValue ?? ($0 as? NSTextField)?.stringValue }.first
      }
      for inCorner in [false, true] {
        ModalPresenter.hasCorner = inCorner ? hadCorner : false
        let forClaude = AgentQuestion(agent: confirmed, site: "github.com")
        forClaude.behind = unconfirmed
        ctx.expect(!forClaude.allowsEverySite, "doing the work of an agent Dew can't confirm: no every site")
        let modal = ModalPresenter.Modal.agentPermission(forClaude)
        app.modals.present(modal)
        ctx.expectEqual(app.modals.isInCorner(modal), inCorner, "where it shows")
        try await ctx.waitUntil("whose task it is, in the corner: \(inCorner)", timeout: 5) { notice() != nil }
        ctx.expect(notice()?.hasPrefix("Claude Code started this task.") == true, "it says whose task it is", notice() ?? "none")
        if !inCorner { await both("modal 5 started this task") }
        await close(modal)
      }
      ModalPresenter.hasCorner = hadCorner

      // 3. The card in a chat's column (`AgentDialogCard.inline`), on its own fill over the page's top left.
      let content = try ctx.unwrap(w.contentView, "the window's content")
      for (index, question) in [ask, codexAsk].enumerated() {
        let card = AgentDialogs.permission(app: app, question: question, inline: true) { _, _ in }
        let column = NSView()
        content.addSubview(column)
        column.addSubview(card)
        @MainActor func fit() {
          let h = card.height(width: 410)
          column.frame = CGRect(x: 300, y: content.isFlipped ? 80 : content.bounds.height - h - 30 - 80, width: 440, height: h + 30)
          card.frame = CGRect(x: 15, y: 15, width: 410, height: h)
        }
        @MainActor func shots(_ name: String) async {
          for scheme in [ColorSchemeSetting.light, .dark] {
            app.colorScheme = scheme
            await ctx.sleep(1.2)
            fit()
            content.layoutSubtreeIfNeeded()
            ctx.capture(w, "\(name) \(scheme.rawValue)")
          }
        }
        fit()
        if index == 0 {
          await shots("chat 1 unconfirmed this site")
          try await AgentDialogE2E.pick(ctx, w, control: "agentPermission.scope", row: "agentPermission.scope.list.1")
          fit()
          await shots("chat 2 unconfirmed every site")
          try await chooseAlways(in: w, beside: true)
          fit()
          content.layoutSubtreeIfNeeded()
          let scope = try ctx.unwrap(E2EViewFrames.frame("agentPermission.scope", in: w), "3: the Where dropdown")
          let allow = try ctx.unwrap(E2EViewFrames.frame("promptModal.button.\(alwaysBeside)", in: w), "3: Always allow")
          ctx.expect(abs(scope.midY - allow.midY) < 2, "3: the Always step's buttons stay on one row", "\(scope) \(allow)")
          await shots("chat 3 unconfirmed always step")
        } else {
          await shots("chat 4 confirmed this site")
        }
        column.removeFromSuperview()
      }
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
      @MainActor func run(_ args: [String]) -> Task<RanStatus, Never> {
        Task { @MainActor in
          let result = await shell.run(args + ["--tab", id])
          return RanStatus(status: result.status, stderr: result.stderr)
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
      try await AgentAccessE2E.open(ctx, env, in: w)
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
      try await AgentAccessE2E.open(ctx, env, in: w)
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
      @MainActor func later(_ args: [String]) -> Task<RanWithOutput, Never> {
        Task { @MainActor in
          let result = await dew(args)
          return RanWithOutput(status: result.status, stderr: result.stderr, stdout: result.stdout)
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
      let running = Task { @MainActor in
        let result = await shell.run(["ui", "click", point])
        return RanWithOutput(status: result.status, stderr: result.stderr, stdout: result.stdout)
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
        ctx.expect(says.hasPrefix(AgentPermissionModalView.unknownMakerText + "\n\n"), "the card says so, and not where it is", says)
        ctx.capture(w, "agent permission unsigned copy")
      } else {
        ctx.expect(!says.contains("who made"), "signed by this build's team: the card doesn't say", says)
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
  var pid: pid_t { process.processIdentifier }

  /// `shell`: the shell to run (`scriptShell`: a script named `claude` makes the caller Claude Code, as the parent walk
  /// sees it).
  convenience init(tool: URL, profile: String, folder: URL, shell: URL = URL(fileURLWithPath: "/bin/sh")) throws {
    try self.init(tool: tool, profile: profile, folder: folder, shell: (shell, ["-s"]))
  }

  convenience init(tool: URL, profile: String, folder: URL, shell script: (interpreter: URL, script: URL)) throws {
    try self.init(tool: tool, profile: profile, folder: folder, shell: (script.interpreter, [script.script.path]))
  }

  private init(tool: URL, profile: String, folder: URL, shell: (URL, [String])) throws {
    self.tool = tool; self.profile = profile; self.folder = folder
    process.executableURL = shell.0
    process.arguments = shell.1
    process.standardInput = input
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    process.currentDirectoryURL = folder
    try process.run()
  }

  /// A shell that's a script named `name`, run by an interpreter (perl), as an npm install's agent is run by node: each
  /// line it reads, `/bin/sh` runs.
  static func scriptShell(named name: String, in folder: URL) throws -> (interpreter: URL, script: URL) {
    let script = folder.appendingPathComponent(name)
    try Data("$| = 1;\nwhile (my $line = <STDIN>) { system('/bin/sh', '-c', $line); }\n".utf8).write(to: script)
    return (URL(fileURLWithPath: "/usr/bin/perl"), script)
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
