import AppKit
import DewCore

/// Per-agent, per-site permission for `dew` (`AgentPermissions`): the real tool, run from a shell that
/// stays up between commands (dew ← sh ← Dew), so the shell is "this session". The first command that reads a page asks
/// in the window, with Dew in the background; Don't allow, Allow once, Allow for this session, a late Always, every
/// site, and Remove in Settings each do what they say, and `dew` can't answer its own question.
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
      let key = "app:" + (Bundle.main.bundleIdentifier ?? "")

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
      env.modals.present(.accountPreferences(.advanced))
      try await ctx.waitUntil("Advanced opens", timeout: 3) { E2EViewFrames.frame("preferences.advanced.list", in: w) != nil }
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
        let button = try await ctx.visibleControl("promptModal.button.\(title)", in: w, title)
        await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: w)
      }
      /// Settings › Advanced, then its Agent access row, to the page of answers (`AgentAccessView`).
      @MainActor func openAgentAccess(capturingRow shot: String? = nil) async throws {
        env.modals.present(.accountPreferences(.advanced))
        let link = try await ctx.visibleControl("preferences.link.advanced.agentAccess", in: w, "the Agent access row",
                                                scrollingIn: "preferences.advanced.list")
        if let shot { ctx.capture(w, shot) }
        await E2EInput.click(at: NSPoint(x: link.midX, y: link.midY), in: w)
        try await ctx.waitUntil("Agent access opens", timeout: 3) { E2EViewFrames.frame("preferences.agentAccess.back", in: w) != nil }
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
      let fileOpened = await shell.run(["open", file.absoluteString, "--wait", "--timeout", "15"])
      try ctx.require(fileOpened.status == 0, "dew open a file", fileOpened.stderr)
      let fileID = try ctx.unwrap((fileOpened.json as? [String: Any])?["id"] as? String, "the file page's id")
      shell.end()
      shell = try DewShell(tool: tool, profile: profile, folder: scratch, shell: claude)
      running = read()
      _ = try await question("before every site")
      ctx.expect(E2EViewFrames.frame("promptModal.button.Allow once", in: w) != nil, "Allow once, for this site")
      let everySite = try await ctx.visibleControl("agentPermission.scope.everySite", in: w, "Every site")
      await E2EInput.click(at: NSPoint(x: everySite.midX, y: everySite.midY), in: w)
      try await ctx.waitUntil("Allow once goes for every site", timeout: 3) {
        E2EViewFrames.frame("promptModal.button.Allow once", in: w) == nil
      }
      ctx.capture(w, "agent permission every site")
      try await press("Always allow")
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
      try await click("preferences.menuCell.agentAccess.\(otherKey)", "Codex in the menu", in: try ctx.unwrap(menu, "the menu"))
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
