#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// What a run in the background gives back (a `Task`'s value must be Sendable).
private struct Ran: Sendable { var status: Int32; var stderr: String }

/// With "Allow agents" off, a Dew that asks keeps its socket open only to ask the person "Let …
/// use Dew?" (`AgentSwitchGate`): the real tool, run from Dew's own shell. Not now refuses (exit 4) and
/// keeps quiet; a command that joins the open question doesn't stack a second card; no answer is exit 8; Allow turns the
/// switch on and the waiting command goes ahead.
extension UISuites {
  func addDewAgentSwitchTests(_ s: E2ESuite) {
    s.test("dew cli: with AI agents off, Dew asks to turn them on; Not now and Allow",
           timeout: 120, requires: [.shellDriver]) { [self] ctx in
      let (_, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let permissions = try ctx.unwrap(delegate.agentPermissions, "agent permissions")
      let server = try ctx.unwrap(delegate.services?.commandLine, "the dew socket")
      let (dewArgs, _) = try await dewTool(ctx, delegate)

      // A test run doesn't ask (`AgentPermissions.asks`): this one does, without bouncing the Dock or notifying.
      let asked = permissions.asks, attention = permissions.drawsAttention, limit = AgentPermissions.waitLimit
      permissions.asks = true
      permissions.drawsAttention = false
      AgentPermissions.waitLimit = 6
      ctx.onCleanup {
        if let question = permissions.switchQuestion { permissions.dismissed(question) }
        permissions.asks = asked
        permissions.drawsAttention = attention
        AgentPermissions.waitLimit = limit
        // On again: the quiet after a Not now ends with it.
        app.setBoolPreference(.allowCommandLineControl, true)
        server.update()
      }
      app.setBoolPreference(.allowCommandLineControl, false)
      ctx.expect(server.isListening, "off, a Dew that asks still listens")

      @MainActor func run(_ args: String...) -> Task<Ran, Never> {
        Task { @MainActor in
          let result = await dewArgs(args)
          return Ran(status: result.status, stderr: result.stderr)
        }
      }
      @MainActor func cards() -> Int {
        app.allWindows.reduce(0) { count, window in count + window.cards.shownInWindow.filter { if case .agentSwitch = $0 { true } else { false } }.count }
      }
      @MainActor func question(_ what: String) async throws -> AgentSwitchQuestion {
        try await ctx.waitUntil("Dew asks (\(what))", timeout: 10) {
          permissions.switchQuestion != nil && E2EViewFrames.frame("promptModal.button.Not now", in: w) != nil
        }
        return try ctx.unwrap(permissions.switchQuestion, "the open question")
      }
      @MainActor func press(_ title: String) async throws {
        try await AgentDialogE2E.answer(ctx, title, in: w)
      }

      // What only describes Dew answers without asking (`dew mcp` reads the catalogue as its client starts).
      for args in [["version"], ["catalogue"], ["tabs", "--help"]] {
        ctx.expectEqual(await dewArgs(args).status, 0, "dew \(args.joined(separator: " ")) while off")
      }
      ctx.expect(!permissions.hasOpenQuestion, "nothing asked for help and the catalogue")

      // 1. A command asks (a `--help` that is an option's value isn't help); a second one waits on the same card; Not now
      // refuses both, and keeps quiet.
      let first = run("tabs", "--tab", "--help")
      let asking = try await question("the first command")
      ctx.expectEqual(asking.agent.key, UISuites.ownAppKey(), "about the caller the app found")
      ctx.expectEqual(cards(), 1, "one card")
      let second = run("windows")
      await ctx.sleep(0.5)
      ctx.expectEqual(cards(), 1, "a second command doesn't stack a second card")
      ctx.expect(permissions.questions.isEmpty, "and no site question")
      try await press("Not now")
      let refused = await first.value, refusedToo = await second.value
      ctx.expectEqual(refused.status, 4, "Not now: exit 4 (\(refused.stderr))")
      ctx.expect(refused.stderr.contains("waiting for the person"), "the tool said it was waiting", refused.stderr)
      ctx.expect(refused.stderr.contains("Not now"), "and why it stopped", refused.stderr)
      ctx.expectEqual(refusedToo.status, 4, "the command that joined it too")
      ctx.expect(!app.preferences.allowCommandLineControl, "the switch stays off")
      let started = Date()
      let quiet = await dewArgs(["tabs"])
      ctx.expectEqual(quiet.status, 4, "refused again during the quiet")
      ctx.expect(quiet.stderr.contains("won't ask them again for 5 minutes"), "saying for how long: the first Not now's 5 minutes",
                 quiet.stderr)
      ctx.expect(quiet.stderr.contains("Settings › AI"), "and where the person can turn agents on", quiet.stderr)
      // Kept in the Mac's settings, so a relaunch (an update) doesn't ask sooner.
      ctx.expectEqual(AgentSwitchGate(defaults: app.machineDefaults), permissions.gate, "the quiet is saved")
      ctx.expect(Date().timeIntervalSince(started) < 3 && !permissions.hasOpenQuestion, "at once, without asking")

      // Turning the switch on and off again (here, Settings' way) ends the quiet: the next command asks again.
      app.setBoolPreference(.allowCommandLineControl, true)
      app.setBoolPreference(.allowCommandLineControl, false)
      ctx.expectEqual(AgentSwitchGate(defaults: app.machineDefaults), AgentSwitchGate(), "and nothing of it stays saved")

      // 2. No answer within the wait: exit 8, and the question stays open for the next try.
      let unanswered = run("tabs")
      _ = try await question("after the quiet")
      let late = await unanswered.value
      ctx.expectEqual(late.status, DewCommands.unansweredCode, "no answer: exit \(DewCommands.unansweredCode) (\(late.stderr))")
      ctx.expect(late.stderr.contains("haven't answered"), "saying so", late.stderr)
      ctx.expect(permissions.switchQuestion != nil && cards() == 1, "the question is still open")

      // 3. The next try waits on that same question; Allow turns the switch on and the command goes ahead.
      let retry = run("tabs")
      await ctx.sleep(0.5)
      ctx.expectEqual(cards(), 1, "still one card")
      try await press("Turn on AI agents")
      let allowed = await retry.value
      ctx.expectEqual(allowed.status, 0, "Allow: the command ran (\(allowed.stderr))")
      ctx.expect(app.preferences.allowCommandLineControl, "Allow turned the switch on")
      ctx.expect(!permissions.hasOpenQuestion && cards() == 0, "the card went")
      ctx.expectEqual(await dewArgs(["tabs"]).status, 0, "and the next command runs without asking")

      // The card as the person sees it for an agent (the tool here runs in Dew's own shell, so it's named "Dew").
      app.setBoolPreference(.allowCommandLineControl, false)
      let claude = AgentIdentity(name: "Claude Code", key: "claude-code", kind: .agent, session: AgentSession(pid: 1, started: 0))
      let shown = Task { @MainActor in await permissions.askToTurnOn(for: claude, notice: { _ in }) }
      _ = try await question("for Claude Code")
      ctx.capture(w, "agent switch question")
      try await press("Not now")
      ctx.expectEqual(await shown.value, .denied, "Not now")

      // 4. Where a window has no corner for it (`ModalPresenter.hasCorner`) the ask is a card over the window, and Esc is its
      // Not now. Out of sight (the card hidden, or a place it's in: the shell while signed out) an Esc is for what shows,
      // never the person's answer: the question stays open, and no quiet starts.
      let hadCorner = ModalPresenter.hasCorner
      ModalPresenter.hasCorner = false
      ctx.onCleanup { ModalPresenter.hasCorner = hadCorner }
      @MainActor func cardShown() -> AgentDialogCard? {
        func find(_ view: NSView) -> AgentDialogCard? {
          if let card = view as? AgentDialogCard, !card.isHiddenOrHasHiddenAncestor { return card }
          return view.subviews.lazy.compactMap(find).first
        }
        return (w.contentView?.superview).flatMap(find)
      }
      let centred = Task { @MainActor in await permissions.askToTurnOn(for: claude, notice: { _ in }) }
      try await ctx.waitUntil("the ask as a card over the window", timeout: 5) { cardShown() != nil }
      let card = try ctx.unwrap(cardShown(), "the agent's card over the window")
      await ctx.sleep(0.4)  // its fade in
      let gate = permissions.gate
      card.isHidden = true
      ctx.onCleanup { card.isHidden = false }
      await E2EInput.press(.escape, in: w)
      await ctx.sleep(0.5)
      card.isHidden = false
      ctx.expect(permissions.switchQuestion != nil, "Esc doesn't answer the card while it's out of sight")
      ctx.expectEqual(permissions.gate, gate, "and starts no quiet")
      await E2EInput.press(.escape, in: w)
      ctx.expectEqual(await centred.value, .denied, "shown again, Esc is Not now")
    }
  }
}
