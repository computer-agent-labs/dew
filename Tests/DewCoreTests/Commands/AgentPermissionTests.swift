import XCTest
@testable import DewCore

/// Who is behind a `dew` connection (`AgentIdentity.resolve`, over made-up process tables), the site an agent is asked
/// about (`AgentSite`), and the person's answers (`AgentGrantStore`): matching, "this session" ending with its process.
@MainActor
final class AgentPermissionTests: XCTestCase {
  /// A made-up process table: pid → record.
  struct FakeTable: ProcessTable {
    var records: [Int32: ProcessRecord]
    var teams: [Int32: String] = [:]
    init(_ records: [ProcessRecord], teams: [Int32: String] = [:]) {
      self.records = Dictionary(uniqueKeysWithValues: records.map { ($0.pid, $0) })
      self.teams = teams
    }
    func process(_ pid: Int32) -> ProcessRecord? { records[pid] }
    func signingTeam(ofProcess pid: Int32) -> String? { teams[pid] }
  }

  static let terminal = ProcessRecord.AppBundle(path: "/System/Applications/Utilities/Terminal.app", identifier: "com.apple.Terminal", name: "Terminal")
  static let cursor = ProcessRecord.AppBundle(path: "/Applications/Cursor.app", identifier: "com.todesktop.230313mzl4w4u92", name: "Cursor")
  static let claudeApp = ProcessRecord.AppBundle(path: "/Applications/Claude.app", identifier: "com.anthropic.claudefordesktop", name: "Claude")

  func p(_ pid: Int32, _ parent: Int32, _ path: String, _ args: [String] = [], app: ProcessRecord.AppBundle? = nil, started: TimeInterval? = nil) -> ProcessRecord {
    ProcessRecord(pid: pid, parent: parent, path: path, arguments: args.isEmpty ? [path] : args, started: started ?? TimeInterval(pid) * 10, app: app)
  }

  /// dew ← zsh -c ← <agent> ← zsh ← login ← Terminal
  func terminalChain(agent: ProcessRecord) -> [ProcessRecord] {
    [p(900, 800, "/usr/local/bin/dew", ["dew", "click", "@3"]),
     p(800, agent.pid, "/bin/zsh", ["/bin/zsh", "-c", "dew click @3"]),
     agent,
     p(400, 300, "/bin/zsh", ["-zsh"]),
     p(300, 200, "/usr/bin/login", ["login", "-pf", "me"]),
     p(200, 1, "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", app: Self.terminal)]
  }

  // MARK: The parent walk

  func testClaudeCodeNativeBinaryUnderTerminal() {
    let agent = p(500, 400, "/Users/me/.local/share/claude/versions/2.0.30", ["claude"], started: 1234.5)
    let identity = AgentIdentity.resolve(peer: 900, in: FakeTable(terminalChain(agent: agent), teams: [500: "Q6L2SF6YDW"]))
    XCTAssertEqual(identity.name, "Claude Code")
    XCTAssertEqual(identity.key, "claude-code")
    XCTAssertEqual(identity.kind, .agent)
    XCTAssertEqual(identity.session, AgentSession(pid: 500, started: 1234.5), "the agent's own process is the session")
    XCTAssertEqual(identity.signedBy, "Q6L2SF6YDW")
  }

  func testNodeAgentsByTheirScript() {
    let claude = p(500, 400, "/opt/homebrew/bin/node", ["node", "/opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/cli.js"])
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: FakeTable(terminalChain(agent: claude))).key, "claude-code")
    let gemini = p(500, 400, "/opt/homebrew/Cellar/node/22.1.0/bin/node", ["node", "--no-warnings", "/opt/homebrew/bin/gemini"])
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: FakeTable(terminalChain(agent: gemini))).name, "Gemini CLI")
    let codex = p(500, 400, "/opt/homebrew/lib/node_modules/@openai/codex/bin/codex-aarch64-apple-darwin", ["codex"])
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: FakeTable(terminalChain(agent: codex))).name, "Codex")
    let aider = p(500, 400, "/usr/local/bin/python3.12", ["python3.12", "/Users/me/.local/bin/aider"])
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: FakeTable(terminalChain(agent: aider))).name, "Aider")
  }

  func testWordsInAPromptDontMakeAnAgent() {
    // `python script.py "ask claude"`: only the program and its script count, not what it's told.
    let script = p(500, 400, "/usr/bin/python3", ["python3", "/tmp/run.py", "claude", "--use", "@anthropic-ai/claude-code"])
    let identity = AgentIdentity.resolve(peer: 900, in: FakeTable(terminalChain(agent: script)))
    XCTAssertEqual(identity.kind, .app)
    XCTAssertEqual(identity.name, "Terminal")
  }

  func testNoAgentIsTheTerminalAndItsTabIsTheSession() {
    let shell = p(500, 400, "/bin/bash", ["bash", "deploy.sh"])
    let identity = AgentIdentity.resolve(peer: 900, in: FakeTable(terminalChain(agent: shell), teams: [200: "APPLE"]))
    XCTAssertEqual(identity.name, "Terminal")
    XCTAssertEqual(identity.key, "app:com.apple.Terminal")
    XCTAssertEqual(identity.kind, .app)
    XCTAssertEqual(identity.session.pid, 300, "the process Terminal started for the tab (login)")
    XCTAssertEqual(identity.bundleIdentifier, "com.apple.Terminal")
    XCTAssertEqual(identity.signedBy, "APPLE", "the app's main process's signature")
  }

  func testTheNearestAgentWins() {
    // Codex run by Claude Code: Codex is the one asking.
    let table = FakeTable([
      p(900, 800, "/usr/local/bin/dew"),
      p(800, 700, "/opt/homebrew/bin/codex", ["codex", "exec", "fix it"]),
      p(700, 600, "/Users/me/.local/share/claude/versions/2.0.30", ["claude"]),
      p(600, 1, "/bin/zsh"),
    ])
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: table).key, "codex")
  }

  func testAgentAppsByBundleAndTheirSessionIsWhatTheyStarted() {
    // A shell in Cursor's terminal: dew ← zsh ← Cursor Helper (Plugin) ← Cursor.
    let table = FakeTable([
      p(900, 800, "/usr/local/bin/dew"),
      p(800, 710, "/bin/zsh"),
      p(710, 700, "/Applications/Cursor.app/Contents/Frameworks/Cursor Helper (Plugin).app/Contents/MacOS/Cursor Helper (Plugin)", app: Self.cursor),
      p(700, 1, "/Applications/Cursor.app/Contents/MacOS/Cursor", app: Self.cursor),
    ])
    let identity = AgentIdentity.resolve(peer: 900, in: table)
    XCTAssertEqual(identity.name, "Cursor")
    XCTAssertEqual(identity.kind, .agent)
    XCTAssertEqual(identity.session.pid, 800)
    // The Claude app runs `dew mcp` itself: the peer is what it started.
    let mcp = FakeTable([p(900, 700, "/usr/local/bin/dew", ["dew", "mcp"]), p(700, 1, "/Applications/Claude.app/Contents/MacOS/Claude", app: Self.claudeApp)])
    let claude = AgentIdentity.resolve(peer: 900, in: mcp)
    XCTAssertEqual(claude.key, "claude")
    XCTAssertEqual(claude.session.pid, 900)
  }

  func testAnAppleEventFromAnOsascriptAnAppStartedIsTheAppsForItsWholeRun() {
    let raycast = ProcessRecord.AppBundle(path: "/Applications/Raycast.app", identifier: "com.raycast.macos", name: "Raycast")
    // Raycast runs each script in an osascript of its own: the session is Raycast's process, not that osascript's.
    let launcher = FakeTable([p(900, 700, "/usr/bin/osascript", ["osascript", "-e", "…"]),
                              p(700, 1, "/Applications/Raycast.app/Contents/MacOS/Raycast", app: raycast)])
    let fromLauncher = AgentIdentity.resolve(appleEventSender: 900, in: launcher)
    XCTAssertEqual(fromLauncher.name, "Raycast")
    XCTAssertEqual(fromLauncher.key, "app:com.raycast.macos")
    XCTAssertEqual(fromLauncher.session.pid, 700)
    XCTAssertEqual(fromLauncher.sessionKind, .own)
    // The same osascript over the socket's rule would be its own short session.
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: launcher).session.pid, 900)

    // Raycast's store extensions run theirs from Raycast's own Node, outside Raycast.app: still Raycast's whole run.
    let viaNode = FakeTable([p(901, 800, "/usr/bin/osascript", ["osascript", "-e", "…"]),
                             p(800, 700, "/Users/me/Library/Application Support/com.raycast.macos/node/22.14.0/bin/node", ["node"]),
                             p(700, 1, "/Applications/Raycast.app/Contents/MacOS/Raycast", app: raycast)])
    let fromExtension = AgentIdentity.resolve(appleEventSender: 901, in: viaNode)
    XCTAssertEqual(fromExtension.key, "app:com.raycast.macos")
    XCTAssertEqual(fromExtension.session.pid, 700)
    XCTAssertEqual(fromExtension.sessionKind, .own)
    XCTAssertEqual(AgentIdentity.resolve(peer: 901, in: viaNode).session.pid, 800, "over the socket: the Node")

    // A shell script command's osascript: that run's shell, as a terminal's tab is.
    let viaShell = FakeTable([p(902, 801, "/usr/bin/osascript", ["osascript", "-e", "…"]),
                              p(801, 700, "/bin/bash", ["bash", "script.sh"]),
                              p(700, 1, "/Applications/Raycast.app/Contents/MacOS/Raycast", app: raycast)])
    let fromShellScript = AgentIdentity.resolve(appleEventSender: 902, in: viaShell)
    XCTAssertEqual(fromShellScript.key, "app:com.raycast.macos")
    XCTAssertEqual(fromShellScript.session.pid, 801)

    // An app sending the event itself (Script Editor): its own process, as before.
    let itself = AgentIdentity.resolve(appleEventSender: 700, in: launcher)
    XCTAssertEqual(itself.session.pid, 700)

    // A terminal's osascript: still the tab (login), not the terminal app.
    let terminal = FakeTable(terminalChain(agent: p(500, 400, "/bin/zsh", ["zsh"])).map {
      $0.pid == 900 ? p(900, 800, "/usr/bin/osascript", ["osascript", "-e", "…"]) : $0
    })
    let fromTerminal = AgentIdentity.resolve(appleEventSender: 900, in: terminal)
    XCTAssertEqual(fromTerminal.name, "Terminal")
    XCTAssertEqual(fromTerminal.session.pid, 300)

    // An agent's osascript: the agent, its own process.
    let agent = FakeTable(terminalChain(agent: p(500, 400, "/Users/me/.local/bin/claude", ["claude"])).map {
      $0.pid == 900 ? p(900, 800, "/usr/bin/osascript", ["osascript", "-e", "…"]) : $0
    })
    let fromAgent = AgentIdentity.resolve(appleEventSender: 900, in: agent)
    XCTAssertEqual(fromAgent.key, "claude-code")
    XCTAssertEqual(fromAgent.session.pid, 500)
  }

  func testDewMCPRunsForTheAgentThatStartedIt() {
    // `dew mcp` is the peer: a long-running dew a client started. The dew itself is never the caller.
    let viaDisclaimer = FakeTable([
      p(900, 720, "/Applications/Dew.app/Contents/Helpers/dew", ["/Applications/Dew.app/Contents/Helpers/dew", "mcp"]),
      p(720, 700, "/Applications/Claude.app/Contents/Helpers/disclaimer"),
      p(700, 1, "/Applications/Claude.app/Contents/MacOS/Claude", app: Self.claudeApp),
    ])
    let desktop = AgentIdentity.resolve(peer: 900, in: viaDisclaimer)
    XCTAssertEqual(desktop.key, "claude")
    XCTAssertEqual(desktop.name, "Claude")
    XCTAssertEqual(desktop.session.pid, 720, "the server the app started")
    XCTAssertEqual(desktop.sessionKind, .started)

    let codex = AgentIdentity.resolve(peer: 900, in: FakeTable(terminalChain(agent: p(500, 400, "/opt/homebrew/bin/codex", ["codex"])).map {
      $0.pid == 900 ? p(900, 500, "/usr/local/bin/dew", ["dew", "mcp"]) : $0
    }))
    XCTAssertEqual(codex.key, "codex")
    XCTAssertEqual(codex.session.pid, 500, "the Codex CLI's own process (only an agent app's session is what it started)")

    let claudeCode = AgentIdentity.resolve(peer: 900, in: FakeTable(terminalChain(agent: p(500, 400, "/Users/me/.local/bin/claude", ["claude"])).map {
      $0.pid == 900 ? p(900, 500, "/usr/local/bin/dew", ["dew", "mcp"]) : $0
    }))
    XCTAssertEqual(claudeCode.key, "claude-code")
    XCTAssertEqual(claudeCode.name, "Claude Code")
    XCTAssertEqual(claudeCode.session.pid, 500, "Claude Code's own process")
  }

  func testClaudeCodeInsideTheClaudeAppIsClaudeCode() {
    let table = FakeTable([
      p(900, 800, "/usr/local/bin/dew"),
      p(800, 750, "/bin/zsh"),
      // A tool the app carries runs as no app (`LiveProcessTable.app(containing:)`): it goes by its name.
      p(750, 700, "/Applications/Claude.app/Contents/Resources/claude-code/claude", ["claude"]),
      p(700, 1, "/Applications/Claude.app/Contents/MacOS/Claude", app: Self.claudeApp),
    ])
    let identity = AgentIdentity.resolve(peer: 900, in: table)
    XCTAssertEqual(identity.key, "claude-code")
    XCTAssertEqual(identity.session.pid, 750, "Claude Code's own process")
  }

  func testClaudeCodeFromTheClaudeAppsSupportFolder() {
    // As the Claude app runs it: dew ← bash ← claude.app/…/claude ← disclaimer ← Claude.
    let claudeCode = ProcessRecord.AppBundle(path: "/Users/me/Library/Application Support/Claude/claude-code/2.1.309/x/claude.app",
                                             identifier: "com.anthropic.claude-code", name: "Claude Code")
    let table = FakeTable([
      p(900, 800, "/usr/local/bin/dew"),
      p(800, 750, "/opt/homebrew/bin/bash"),
      p(750, 720, claudeCode.path + "/Contents/MacOS/claude", ["claude", "--output-format", "stream-json"], app: claudeCode),
      p(720, 700, "/Applications/Claude.app/Contents/Helpers/disclaimer"),
      p(700, 1, "/Applications/Claude.app/Contents/MacOS/Claude", app: Self.claudeApp),
    ])
    let identity = AgentIdentity.resolve(peer: 900, in: table)
    XCTAssertEqual(identity.key, "claude-code")
    XCTAssertEqual(identity.session.pid, 750, "Claude Code's own process, not what it started")
  }

  func testNoAppNoAgentNamesTheOutermostProgram() {
    let table = FakeTable([p(900, 800, "/usr/local/bin/dew"), p(800, 700, "/bin/zsh"), p(700, 1, "/opt/homebrew/bin/tmux", ["tmux"])])
    let identity = AgentIdentity.resolve(peer: 900, in: table)
    XCTAssertEqual(identity.name, "tmux")
    XCTAssertEqual(identity.key, "exe:tmux")
    XCTAssertEqual(identity.kind, .unknown)
    XCTAssertEqual(identity.session.pid, 700)
    XCTAssertEqual(identity.sessionKind, .own, "tmux lasts")
    // An `sh -c 'dew …'` whose parent went: every such chain looks the same, so no session.
    let orphan = AgentIdentity.resolve(peer: 900, in: FakeTable([p(900, 800, "/usr/local/bin/dew"), p(800, 1, "/bin/sh", ["sh", "-c", "dew js 1"])]))
    XCTAssertEqual(orphan.key, "exe:sh")
    XCTAssertEqual(orphan.sessionKind, .none)
  }

  func testSessionKindsSayWhatTheSessionIs() {
    let claude = p(500, 400, "/Users/me/.local/share/claude/versions/2.0.30", ["claude"])
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: FakeTable(terminalChain(agent: claude))).sessionKind, .own)
    let shell = p(500, 400, "/bin/bash", ["bash"])
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: FakeTable(terminalChain(agent: shell))).sessionKind, .started, "a terminal's tab")
    let cursor = FakeTable([
      p(900, 800, "/usr/local/bin/dew"), p(800, 710, "/bin/zsh"),
      p(710, 700, "/Applications/Cursor.app/Contents/Frameworks/Cursor Helper (Plugin).app/Contents/MacOS/Cursor Helper (Plugin)", app: Self.cursor),
      p(700, 1, "/Applications/Cursor.app/Contents/MacOS/Cursor", app: Self.cursor),
    ])
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: cursor).sessionKind, .started, "what Cursor started, not Cursor")
  }

  func testADewWhoseShellIsGoneHasNoSession() {
    // Reparented to launchd: only the tool itself is left.
    let identity = AgentIdentity.resolve(peer: 900, in: FakeTable([p(900, 1, "/Applications/Dew.app/Contents/Helpers/dew", ["dew", "js", "1"])]))
    XCTAssertEqual(identity.sessionKind, .none)
    XCTAssertEqual(identity.kind, .unknown)
    XCTAssertEqual(identity.name, "an unknown program")
  }

  func testTheDewToolIsNeverTheAgentWhateverItCallsItself() {
    // `exec -a claude dew js …` from a plain shell.
    let table = FakeTable([p(900, 800, "/Applications/Dew.app/Contents/Helpers/dew", ["claude", "js", "1"]), p(800, 1, "/opt/homebrew/bin/tmux", ["tmux"])])
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: table).key, "exe:tmux")
  }

  func testAGoneOrLoopingTableStillAnswers() {
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: FakeTable([])).key, "unknown")
    let loop = FakeTable([p(900, 800, "/usr/local/bin/dew"), p(800, 900, "/bin/zsh")])
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: loop).kind, .unknown, "a cycle ends the walk")
  }

  func testLiveTableFindsThisProcess() {
    let table = LiveProcessTable()
    let me = table.process(getpid())
    XCTAssertNotNil(me)
    XCTAssertEqual(me?.parent, getppid())
    XCTAssertFalse(me?.arguments.isEmpty ?? true)
    XCTAssertTrue(AgentSession(pid: getpid(), started: me?.started ?? 0).isAlive(in: table))
    XCTAssertFalse(AgentSession(pid: getpid(), started: (me?.started ?? 0) - 5).isAlive(in: table), "a reused pid isn't the same process")
  }

  func testAToolTheMacRecordsAsAnAppIsntOne() {
    // macOS records a tool that sends Apple events (osascript), or Raycast's Node, as a running app whose bundle is the
    // executable itself: that's no app, so the walk goes on to the app that ran it.
    let osascript = LiveProcessTable.RunningApp(bundleURL: URL(fileURLWithPath: "/usr/bin/osascript"), bundleIdentifier: nil,
                                                name: "osascript", executableURL: URL(fileURLWithPath: "/usr/bin/osascript"))
    XCTAssertNil(LiveProcessTable.identify(path: "/usr/bin/osascript") { osascript }.app)
    XCTAssertNil(LiveProcessTable.identify(path: "") { osascript }.app)
    let node = "/Users/me/Library/Application Support/com.raycast.macos/NodeJS/runtime/22.23.5/bin/node"
    let raycastNode = LiveProcessTable.RunningApp(bundleURL: URL(fileURLWithPath: node), bundleIdentifier: nil,
                                                  name: "Raycast Helper (Extensions)", executableURL: URL(fileURLWithPath: node))
    let helper = LiveProcessTable.identify(path: node) { raycastNode }
    XCTAssertNil(helper.app)
    XCTAssertEqual(helper.path, node, "the kernel's path stays")
  }

  func testAnAppWithoutAPathIsFoundByLaunchServicesAndNeverByItsArguments() {
    let claudeApp = LiveProcessTable.RunningApp(bundleURL: URL(fileURLWithPath: "/Applications/Claude.app"),
                                                bundleIdentifier: "com.anthropic.claudefordesktop", name: "Claude",
                                                executableURL: URL(fileURLWithPath: "/Applications/Claude.app/Contents/MacOS/Claude"))
    // The kernel's path first, when it leads to an app: LaunchServices isn't asked.
    var asked = false
    let byPath = LiveProcessTable.identify(path: "/Applications/Claude.app/Contents/MacOS/Claude") { asked = true; return claudeApp }
    XCTAssertFalse(asked)
    XCTAssertEqual(byPath.path, "/Applications/Claude.app/Contents/MacOS/Claude")
    // No path: LaunchServices' record of the app.
    let byLaunchServices = LiveProcessTable.identify(path: "") { claudeApp }
    XCTAssertEqual(byLaunchServices.path, "/Applications/Claude.app/Contents/MacOS/Claude")
    XCTAssertEqual(byLaunchServices.app?.identifier, "com.anthropic.claudefordesktop")
    let noExecutable = LiveProcessTable.identify(path: "") { LiveProcessTable.RunningApp(bundleURL: claudeApp.bundleURL, bundleIdentifier: claudeApp.bundleIdentifier) }
    XCTAssertEqual(noExecutable.path, "")
    XCTAssertEqual(noExecutable.app?.name, "Claude", "the bundle's name")
    // A path that doesn't lead to an app (a shell, a tool): LaunchServices' record when it has one, else no app.
    let odd = LiveProcessTable.identify(path: "/somewhere/Dew") { claudeApp }
    XCTAssertEqual(odd.path, "/somewhere/Dew", "the kernel's path stays")
    XCTAssertEqual(odd.app?.identifier, "com.anthropic.claudefordesktop")
    XCTAssertNil(LiveProcessTable.identify(path: "/bin/zsh") { nil }.app)
    XCTAssertEqual(LiveProcessTable.identify(path: "/Applications/Claude.app/Contents/MacOS//Claude") { nil }.app?.path, "/Applications/Claude.app",
                   "a doubled slash is the same path")
    // Neither: nothing.
    let neither = LiveProcessTable.identify(path: "") { nil }
    XCTAssertEqual(neither.path, "")
    XCTAssertNil(neither.app)

    // The Claude app found by LaunchServices alone is the Claude app.
    let mcp = FakeTable([p(900, 700, "/usr/local/bin/dew", ["dew", "mcp"]),
                         ProcessRecord(pid: 700, parent: 1, path: "", arguments: ["claude"], started: 7000, app: noExecutable.app)])
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: mcp).key, "claude")
    // One that can't be told isn't anyone by what it says: not Claude Code by an argv[0] of claude, nor named by it.
    let unknown = FakeTable([p(900, 800, "/usr/local/bin/dew"), p(800, 700, "/bin/zsh"),
                             ProcessRecord(pid: 700, parent: 1, path: "", arguments: ["/Users/me/.local/bin/claude"], started: 7000)])
    let identity = AgentIdentity.resolve(peer: 900, in: unknown)
    XCTAssertNotEqual(identity.key, "claude-code")
    XCTAssertEqual(identity.key, "unknown")
    XCTAssertEqual(identity.sessionKind, .none, "nothing lasting")

    // Nor does it get what's above it: an agent whose executable was deleted under it isn't its terminal.
    let deleted = FakeTable(terminalChain(agent: ProcessRecord(pid: 500, parent: 400, path: "", arguments: ["claude"], started: 5000)))
    let orphan = AgentIdentity.resolve(peer: 900, in: deleted)
    XCTAssertEqual(orphan.key, "unknown", "not app:com.apple.Terminal")
    XCTAssertEqual(orphan.sessionKind, .none)
  }

  // MARK: Shortcuts

  static let macHelper = "/System/Library/PrivateFrameworks/WorkflowKit.framework/XPCServices/ShortcutsMacHelper.xpc/Contents/MacOS/ShortcutsMacHelper"

  func testShortcutsRunnersAreKnownOnlyAtTheirOwnPlace() {
    XCTAssertEqual(LiveProcessTable.shortcutsRunner(at: Self.macHelper), "com.apple.WorkflowKit.MacHelper")
    XCTAssertEqual(LiveProcessTable.shortcutsRunner(at: LiveProcessTable.shortcutsServices
                     + "BackgroundShortcutRunner.xpc/Contents/MacOS/BackgroundShortcutRunner"), "com.apple.WorkflowKit.BackgroundShortcutRunner")
    // A copy elsewhere, another service in the folder (ShortcutsViewService too), another framework's service, or a service
    // shared by every app's pages (WebKit's): none.
    XCTAssertNil(LiveProcessTable.shortcutsRunner(at: "/tmp/ShortcutsMacHelper.xpc/Contents/MacOS/ShortcutsMacHelper"))
    XCTAssertNil(LiveProcessTable.shortcutsRunner(at: LiveProcessTable.shortcutsServices + "CatalystHelper.xpc/Contents/MacOS/CatalystHelper"))
    XCTAssertNil(LiveProcessTable.shortcutsRunner(at: LiveProcessTable.shortcutsServices + "ShortcutsViewService.xpc/Contents/MacOS/ShortcutsViewService"),
                 "one long-lived service per user: a session there wouldn't be one run")
    XCTAssertNil(LiveProcessTable.shortcutsRunner(at: LiveProcessTable.shortcutsServices + "ShortcutsMacHelper.xpc/Contents/MacOS/Other"))
    XCTAssertNil(LiveProcessTable.shortcutsRunner(at: LiveProcessTable.shortcutsServices + "ShortcutsMacHelper.xpc/Contents/MacOS/ShortcutsMacHelper/x"))
    XCTAssertNil(LiveProcessTable.shortcutsRunner(at: "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/"
                                                  + "com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent"))
    XCTAssertEqual(LiveProcessTable.shortcutsApp.identifier, "com.apple.shortcuts")
    XCTAssertTrue(LiveProcessTable.shortcutsApp.isRunner)
  }

  func testApplesOwnCodeIsCheckedOnTheRunningProcess() throws {
    let sleep = Process()
    sleep.executableURL = URL(fileURLWithPath: "/bin/sleep")
    sleep.arguments = ["10"]
    try sleep.run()
    defer { sleep.terminate() }
    XCTAssertTrue(LiveProcessTable.isApplesOwn(sleep.processIdentifier, identifier: "com.apple.sleep"))
    XCTAssertFalse(LiveProcessTable.isApplesOwn(sleep.processIdentifier, identifier: "com.apple.WorkflowKit.MacHelper"),
                   "Apple's, but not that service")
    XCTAssertFalse(LiveProcessTable.isApplesOwn(getpid(), identifier: "com.apple.WorkflowKit.MacHelper"), "not Apple's")
  }

  func testAShortcutsScriptIsShortcuts() {
    // What a run showed on macOS 26: each run's ShortcutsMacHelper, started by launchd, sends Run AppleScript's events
    // itself and starts Run Shell Script's shell.
    let shortcuts = LiveProcessTable.shortcutsApp
    // The Shortcuts app's own process (a `.app` executable: no runner).
    let app = ProcessRecord.AppBundle(path: shortcuts.path, identifier: shortcuts.identifier, name: shortcuts.name)
    let appleScript = AgentIdentity.resolve(appleEventSender: 700, in: FakeTable([p(700, 1, Self.macHelper, app: shortcuts)]))
    XCTAssertEqual(appleScript.name, "Shortcuts")
    XCTAssertEqual(appleScript.key, "app:com.apple.shortcuts", "the same as the Shortcuts app's own")
    XCTAssertEqual(appleScript.kind, .app)
    XCTAssertEqual(appleScript.session.pid, 700, "the run's helper")
    XCTAssertEqual(appleScript.sessionKind, .own)
    XCTAssertTrue(appleScript.sessionIsShortcutRun, "a session is the run")
    let shell = AgentIdentity.resolve(peer: 900, in: FakeTable([p(900, 800, "/Applications/Dew.app/Contents/Helpers/dew", ["dew", "js", "1"]),
                                                               p(800, 700, "/bin/zsh", ["/bin/zsh"]),
                                                               p(700, 1, Self.macHelper, app: shortcuts)]))
    XCTAssertEqual(shell.key, "app:com.apple.shortcuts")
    XCTAssertEqual(shell.session.pid, 800, "the run's shell")
    XCTAssertEqual(shell.sessionKind, .started)
    XCTAssertTrue(shell.sessionIsShortcutRun)
    // An osascript in a Run Shell Script: the run's shell, as for `dew`.
    let osascript = AgentIdentity.resolve(appleEventSender: 600, in: FakeTable([p(600, 800, "/usr/bin/osascript", ["osascript", "-e", "…"]),
                                                                               p(800, 700, "/bin/zsh", ["/bin/zsh"]),
                                                                               p(700, 1, Self.macHelper, app: shortcuts)]))
    XCTAssertEqual(osascript.key, "app:com.apple.shortcuts")
    XCTAssertEqual(osascript.session.pid, 800)
    // An osascript run by something that isn't a shell (python) climbs to the runner, and stops there: still the run,
    // even with the Shortcuts app above it.
    let viaPython = AgentIdentity.resolve(appleEventSender: 600, in: FakeTable([
      p(600, 650, "/usr/bin/osascript", ["osascript", "-e", "…"]), p(650, 700, "/usr/bin/python3", ["python3", "x.py"]),
      p(700, 500, Self.macHelper, app: shortcuts),
      p(500, 1, "/System/Applications/Shortcuts.app/Contents/MacOS/Shortcuts", app: app)]))
    XCTAssertEqual(viaPython.key, "app:com.apple.shortcuts")
    XCTAssertEqual(viaPython.session.pid, 700, "the run's helper, not the Shortcuts app")
    XCTAssertTrue(viaPython.sessionIsShortcutRun)
    // A runner under the Shortcuts app itself still lasts its one run, not the app's life.
    let underApp = AgentIdentity.resolve(appleEventSender: 700, in: FakeTable([p(700, 500, Self.macHelper, app: shortcuts),
                                                                              p(500, 1, "/System/Applications/Shortcuts.app/Contents/MacOS/Shortcuts", app: app)]))
    XCTAssertEqual(underApp.session.pid, 700)
    // The Shortcuts app's own process isn't a run.
    XCTAssertFalse(AgentIdentity.resolve(appleEventSender: 500, in: FakeTable([p(500, 1, "/System/Applications/Shortcuts.app/Contents/MacOS/Shortcuts",
                                                                                  app: app)])).sessionIsShortcutRun)
    // Not recognised (not at its place, not Apple's): what it was before, once only.
    let unknown = AgentIdentity.resolve(appleEventSender: 700, in: FakeTable([p(700, 1, Self.macHelper)]))
    XCTAssertEqual(unknown.key, "unknown")
    XCTAssertEqual(unknown.sessionKind, .none)
  }

  func testOnlyAnAppsOwnExecutablesRunAsTheApp() {
    XCTAssertEqual(LiveProcessTable.app(containing: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal")?.path,
                   "/System/Applications/Utilities/Terminal.app")
    XCTAssertEqual(LiveProcessTable.app(containing: "/Applications/Cursor.app/Contents/Frameworks/Cursor Helper (Plugin).app/Contents/MacOS/Cursor Helper (Plugin)")?.path,
                   "/Applications/Cursor.app", "a helper app is its outer app's")
    XCTAssertNil(LiveProcessTable.app(containing: "/Applications/Dew.app/Contents/Helpers/dew"), "the dew tool isn't Dew running")
    XCTAssertNil(LiveProcessTable.app(containing: "/Applications/Claude.app/Contents/Resources/claude-code/claude"))
    XCTAssertNil(LiveProcessTable.app(containing: "/usr/bin/login"))
  }

  // MARK: Sites

  func testSiteIsTheRegistrableDomain() {
    XCTAssertEqual(AgentSite.site(of: URL(string: "https://gist.github.com/me")), "github.com")
    XCTAssertEqual(AgentSite.site(of: URL(string: "http://github.com:8080/")), "github.com", "scheme and port don't matter")
    XCTAssertEqual(AgentSite.site(of: URL(string: "https://www.bbc.co.uk/news")), "bbc.co.uk")
    XCTAssertEqual(AgentSite.site(of: URL(string: "https://alice.github.io/")), "alice.github.io", "shared hosting: each user is a site")
    XCTAssertEqual(AgentSite.site(of: URL(string: "http://127.0.0.1:4000/x")), "127.0.0.1")
    XCTAssertEqual(AgentSite.site(of: URL(string: "http://localhost:3000/")), "localhost")
    XCTAssertEqual(AgentSite.site(of: URL(string: "file:///Users/me/a.html")), "files")
    XCTAssertEqual(AgentSite.site(of: URL(string: "chrome://password-manager/passwords")), "chrome://password-manager")
    XCTAssertEqual(AgentSite.site(of: URL(string: "blob:https://mail.google.com/1234")), "google.com")
    XCTAssertEqual(AgentSite.site(of: URL(string: "view-source:https://mail.google.com/mail/u/0/")), "google.com", "the page whose HTML it shows")
    XCTAssertEqual(AgentSite.site(of: URL(string: "http://[2001:db8::1]:8080/")), "2001:db8::1", "an IPv6 address whole")
    XCTAssertNotEqual(AgentSite.site(of: URL(string: "http://[2001:db8::1]/")), AgentSite.site(of: URL(string: "http://[2001:db8::2]/")))
    XCTAssertEqual(AgentSite.site(of: URL(string: "http://[::1]:3000/")), "::1")
    XCTAssertEqual(AgentSite.site(of: URL(string: "https://bad~host.example/")), "https://bad~host.example", "a host the passwords' rule won't take still asks")
    XCTAssertNil(AgentSite.site(of: URL(string: "about:blank")))
    XCTAssertNil(AgentSite.site(of: URL(string: "data:text/html,hi")))
    XCTAssertNil(AgentSite.site(of: nil))
  }

  // MARK: Grants

  final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_000_000) }

  let claude = AgentIdentity(name: "Claude Code", key: "claude-code", kind: .agent, session: AgentSession(pid: 500, started: 10))

  func makeStore(alive: @escaping (AgentSession) -> Bool = { _ in true }, clock: Clock = Clock(), file: URL? = nil) -> AgentGrantStore {
    AgentGrantStore(file: file, isAlive: alive, now: { clock.now })
  }

  func grant(_ scope: AgentGrant.Scope, site: String = "github.com", allowed: Bool = true, key: String = "claude-code",
             kind: AgentGrant.Kind = .control, everySite: Bool = false) -> AgentGrant {
    AgentGrant(agentKey: key, agentName: key == "codex" ? "Codex" : "Claude Code", site: site, scope: scope, allowed: allowed,
               kind: kind, everySite: everySite)
  }

  func testNothingSaidAsks() {
    XCTAssertEqual(makeStore().access(for: claude, site: "github.com"), .ask)
  }

  func testAlwaysIsPerAgentAndSite() {
    let store = makeStore()
    store.record(grant(.always), session: claude.session)
    XCTAssertEqual(store.access(for: claude, site: "github.com"), .allowed)
    var later = claude
    later.session = AgentSession(pid: 777, started: 99)
    XCTAssertEqual(store.access(for: later, site: "github.com"), .allowed, "always: every run of the agent")
    XCTAssertEqual(store.access(for: claude, site: "gitlab.com"), .ask, "another site asks")
    let codex = AgentIdentity(name: "Codex", key: "codex", kind: .agent, session: claude.session)
    XCTAssertEqual(store.access(for: codex, site: "github.com"), .ask, "another agent asks")
  }

  func testThisSessionEndsWithTheAgentProcess() {
    var running: Set<AgentSession> = [claude.session]
    let store = makeStore(alive: { running.contains($0) })
    store.record(grant(.session(claude.session)), session: claude.session)
    XCTAssertEqual(store.access(for: claude, site: "github.com"), .allowed)
    var restarted = claude
    restarted.session = AgentSession(pid: 501, started: 20)
    running.insert(restarted.session)
    XCTAssertEqual(store.access(for: restarted, site: "github.com"), .ask, "a new run of the agent is a new session")
    var reused = claude
    reused.session = AgentSession(pid: 500, started: 30)
    XCTAssertEqual(store.access(for: reused, site: "github.com"), .ask, "the same pid, started later, isn't that session")
    running.remove(claude.session)
    XCTAssertEqual(store.access(for: claude, site: "github.com"), .ask)
    store.prune()
    XCTAssertTrue(store.grants.isEmpty, "a session's answers go once its process has")
  }

  func testDontAllowWinsForTheSessionAndAnswersReplaceEachOther() {
    let store = makeStore()
    store.record(grant(.session(claude.session), allowed: false), session: claude.session)
    XCTAssertEqual(store.access(for: claude, site: "github.com"), .denied)
    store.record(grant(.always), session: claude.session)
    XCTAssertEqual(store.access(for: claude, site: "github.com"), .allowed, "a later Always replaces the session's no")
    XCTAssertEqual(store.grants.count, 1)
  }

  func testALateOnceIsUsedOnceAndRunsOut() {
    let clock = Clock()
    let store = makeStore(clock: clock)
    store.record(grant(.once(claude.session, until: clock.now.addingTimeInterval(600))), session: claude.session)
    guard case .allowedOnce(let id) = store.access(for: claude, site: "github.com") else { return XCTFail("once") }
    store.remove(id: id)
    XCTAssertEqual(store.access(for: claude, site: "github.com"), .ask, "used up")
    store.record(grant(.once(claude.session, until: clock.now.addingTimeInterval(600))), session: claude.session)
    clock.now = clock.now.addingTimeInterval(601)
    XCTAssertEqual(store.access(for: claude, site: "github.com"), .ask, "ran out")
  }

  func testEverySiteAlwaysCoversEverySiteForThatAgentOnly() {
    let store = makeStore()
    store.record(grant(.always, site: "github.com", everySite: true), session: claude.session)
    XCTAssertEqual(store.access(for: claude, site: "github.com"), .allowed)
    XCTAssertEqual(store.access(for: claude, site: "mail.google.com"), .allowed)
    XCTAssertEqual(store.access(for: claude, site: AgentSite.unloadedPage), .allowed, "every page, an unloaded one too")
    var later = claude
    later.session = AgentSession(pid: 777, started: 99)
    XCTAssertEqual(store.access(for: later, site: "gitlab.com"), .allowed, "always: every run of the agent")
    let codex = AgentIdentity(name: "Codex", key: "codex", kind: .agent, session: claude.session)
    XCTAssertEqual(store.access(for: codex, site: "github.com"), .ask, "another agent asks")
    store.remove(id: store.grants[0].id)
    XCTAssertEqual(store.access(for: claude, site: "github.com"), .ask, "removed: asks again")
  }

  /// `dew cdp`: full control of one workspace is its own answer, per workspace; a site's answer doesn't cover it, every
  /// site's does (there's nothing more a workspace's pages could reach).
  func testFullControlOfAWorkspaceIsAskedPerWorkspace() {
    let store = makeStore()
    let ws = UUID(), other = UUID()
    let site = AgentGrant.workspace(ws)
    XCTAssertEqual(store.access(for: claude, site: site, kind: .workspace), .ask)
    store.record(grant(.always, site: "github.com"), session: claude.session)
    XCTAssertEqual(store.access(for: claude, site: site, kind: .workspace), .ask, "a site's answer isn't the workspace's")
    store.record(AgentGrant(agentKey: "claude-code", agentName: "Claude Code", site: site, scope: .session(claude.session), allowed: true,
                            kind: .workspace, title: "fix login"), session: claude.session)
    XCTAssertEqual(store.access(for: claude, site: site, kind: .workspace), .allowed)
    XCTAssertEqual(store.access(for: claude, site: AgentGrant.workspace(other), kind: .workspace), .ask, "another workspace asks")
    XCTAssertEqual(store.access(for: claude, site: "gitlab.com"), .ask, "it allows no site to plain dew commands")
    XCTAssertEqual(store.grants.first { $0.kind == .workspace }?.title, "fix login")
    XCTAssertEqual(AgentAccessView.title(store.grants.first { $0.kind == .workspace }!), "Workspace “fix login”")
    XCTAssertEqual(AgentAccessView.covers([store.grants.first { $0.kind == .workspace }!]), "Full control · This session")
    store.record(grant(.session(claude.session), everySite: true), session: claude.session)
    XCTAssertEqual(store.access(for: claude, site: AgentGrant.workspace(other), kind: .workspace), .allowed, "every site covers any workspace")
    XCTAssertEqual(store.access(for: claude, site: "tools-site", kind: .tools), .ask, "but still not a site's tools")
    let saved = try! JSONEncoder().encode(store.grants)
    XCTAssertEqual(try! JSONDecoder().decode([AgentGrant].self, from: saved), store.grants, "kept with its title")
  }

  /// A workspace's "Don't allow", then every site allowed: the later answer wins, as it does for a site's.
  func testAnEverySiteAllowTakesBackAWorkspacesDontAllow() {
    let store = makeStore()
    let site = AgentGrant.workspace(UUID())
    store.record(AgentGrant(agentKey: "claude-code", agentName: "Claude Code", site: site, scope: .session(claude.session), allowed: false,
                            kind: .workspace, title: "fix login"), session: claude.session)
    XCTAssertEqual(store.access(for: claude, site: site, kind: .workspace), .denied)
    store.record(grant(.session(claude.session), everySite: true), session: claude.session)
    XCTAssertEqual(store.access(for: claude, site: site, kind: .workspace), .allowed)
    XCTAssertFalse(store.grants.contains { $0.kind == .workspace }, "the no is gone")
  }

  func testEverySiteForThisSessionEndsWithTheProcess() {
    var running: Set<AgentSession> = [claude.session]
    let store = makeStore(alive: { running.contains($0) })
    store.record(grant(.always, site: "github.com"), session: claude.session)
    store.record(grant(.session(claude.session), site: "github.com", everySite: true), session: claude.session)
    XCTAssertEqual(store.access(for: claude, site: "example.com"), .allowed)
    var restarted = claude
    restarted.session = AgentSession(pid: 501, started: 20)
    running.insert(restarted.session)
    XCTAssertEqual(store.access(for: restarted, site: "example.com"), .ask, "another session asks")
    XCTAssertEqual(store.access(for: restarted, site: "github.com"), .allowed, "the site's own Always still holds")
    running.remove(claude.session)
    XCTAssertEqual(store.access(for: claude, site: "example.com"), .ask, "the session ended")
    store.prune()
    XCTAssertEqual(store.grants.map(\.site), ["github.com"], "only the session's every-site went")
  }

  func testEverySiteTakesBackTheDontAllowsItCovers() {
    var other = claude
    other.session = AgentSession(pid: 600, started: 60)
    let store = makeStore()
    store.record(grant(.session(claude.session), site: "github.com", allowed: false), session: claude.session)
    store.record(grant(.session(other.session), site: "github.com", allowed: false), session: other.session)
    store.record(grant(.session(claude.session), site: "github.com", everySite: true), session: claude.session)
    XCTAssertEqual(store.access(for: claude, site: "github.com"), .allowed, "the later every site wins in its session")
    XCTAssertEqual(store.access(for: other, site: "github.com"), .denied, "another session's no stays")
    store.record(grant(.always, site: "github.com", everySite: true), session: claude.session)
    XCTAssertEqual(store.access(for: other, site: "github.com"), .allowed, "an every-site Always takes back every session's no")
  }

  func testAnEverySiteGrantShowsFirstAndNoSiteStandsForIt() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("agent-grants-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let store = makeStore(file: file)
    store.record(grant(.always, site: "example.com"), session: claude.session)
    store.record(grant(.always, site: "github.com", everySite: true), session: claude.session)
    XCTAssertEqual(store.byAgent.first?.grants.map(\.everySite), [true, false])
    XCTAssertEqual(store.grants.count, 2, "every site and a site's own answer are kept side by side")
    XCTAssertEqual(makeStore(file: file).grants.map(\.everySite).sorted { !$0 && $1 }, [false, true], "kept as every site")
    // A page whose host is `*` is a site like any other: an answer about it is about it alone.
    let star = try XCTUnwrap(AgentSite.site(of: URL(string: "http://*/")))
    let other = makeStore()
    other.record(grant(.always, site: star), session: claude.session)
    XCTAssertEqual(other.access(for: claude, site: star), .allowed)
    XCTAssertEqual(other.access(for: claude, site: "github.com"), .ask, "a page called * is not every site")
    other.record(grant(.session(claude.session), site: "gitlab.com", allowed: false, everySite: true), session: claude.session)
    XCTAssertEqual(other.access(for: claude, site: "github.com"), .ask, "every site is only ever an allow")
  }

  func testASitesToolsAreAskedAboutApartFromControl() throws {
    let toolsOnly = makeStore()
    toolsOnly.record(grant(.always, site: "shop.example", kind: .tools), session: claude.session)
    XCTAssertEqual(toolsOnly.access(for: claude, site: "shop.example", kind: .tools), .allowed)
    XCTAssertEqual(toolsOnly.access(for: claude, site: "shop.example"), .ask, "a tools allow doesn't cover control")
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("agent-grants-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let store = makeStore(file: file)
    store.record(grant(.always, site: "shop.example"), session: claude.session)
    store.record(grant(.always, site: "github.com", everySite: true), session: claude.session)
    XCTAssertEqual(store.access(for: claude, site: "shop.example", kind: .tools), .ask, "control, every site's too, isn't tools")
    store.record(grant(.session(claude.session), site: "shop.example", allowed: false, kind: .tools), session: claude.session)
    XCTAssertEqual(store.access(for: claude, site: "shop.example", kind: .tools), .denied)
    XCTAssertEqual(store.access(for: claude, site: "shop.example"), .allowed, "a no to its tools leaves control as it was")
    store.record(grant(.always, site: "github.com", everySite: true), session: claude.session)
    XCTAssertEqual(store.access(for: claude, site: "shop.example", kind: .tools), .denied, "every site takes back only control's no")
    store.record(grant(.always, site: "shop.example", kind: .tools), session: claude.session)
    XCTAssertEqual(store.access(for: claude, site: "shop.example", kind: .tools), .allowed, "the later answer replaces the no")
    XCTAssertEqual(store.access(for: claude, site: "other.example", kind: .tools), .ask, "per site")
    let tools = try XCTUnwrap(store.grants.first { $0.kind == .tools })
    XCTAssertEqual(store.grants.count, 3, "the site's control and tools answers are kept side by side")
    XCTAssertEqual(AgentAccessView.rows([tools]).map { AgentAccessView.subtitle($0, showingAgent: true) }, ["Claude Code · Tools"])
    let rows = AgentAccessView.rows(store.byAgent.flatMap(\.grants))
    XCTAssertEqual(rows.map { "\($0.title): \(AgentAccessView.subtitle($0, showingAgent: false))" },
                   ["Every site: Access", "shop.example: Access, Tools"], "a site's access and tools answers in one row")
    XCTAssertEqual(rows.map(\.id), ["claude-code|everySite", "claude-code|shop.example"], "ids by site, whatever a row covers")
    XCTAssertEqual(rows.map(\.elementID), ["agentGrant.claude-code.everySite", "agentGrant.claude-code.shop.example"])
    // Picked, then searched out of sight: still picked, so the button removes it and no more.
    let picked = AgentAccessView.picked([rows[1].id, "claude-code|gone.example"], in: store)
    XCTAssertEqual(picked.map(\.title), ["shop.example"], "a hidden pick counts; one with no answers left doesn't")
    XCTAssertEqual(AgentAccessView.actionTitle(picked: picked.count, agentName: nil), "Remove 1 answer")
    XCTAssertEqual(store.byAgent.first?.grants.map(\.kind), [.control, .control, .tools], "every site, then the site's control, then its tools")
    XCTAssertFalse(grant(.always, kind: .tools, everySite: true).everySite, "a site's tools are never allowed on every site")
    XCTAssertEqual(makeStore(file: file).access(for: claude, site: "shop.example", kind: .tools), .allowed, "kept in the profile")
    // Answers kept before tools were asked about are control.
    let saved = #"[{"agentKey":"claude-code","agentName":"Claude Code","site":"github.com","scope":{"always":{}},"allowed":true,"created":0}]"#
    try Data(saved.utf8).write(to: file)
    XCTAssertEqual(makeStore(file: file).grants.map(\.kind), [.control])
  }

  func testHostsThePasswordsRuleWontTakeAreAddresses() {
    XCTAssertEqual(AgentSite.site(of: URL(string: "http://*/")), "http://*")
    XCTAssertEqual(AgentSite.site(of: URL(string: "https://*:8443/")), "https://*")
    XCTAssertEqual(AgentSite.site(of: URL(string: "view-source:http://*/")), "http://*")
    XCTAssertNotEqual(AgentSite.site(of: URL(string: "http://%2A/")), "*")
    XCTAssertEqual(AgentSite.site(of: URL(string: "http://%2A/"))?.hasPrefix("http://"), true)
  }

  func testAgentAccessWordsTheAnswers() {
    let store = makeStore()
    store.record(grant(.always), session: claude.session)
    store.record(grant(.session(claude.session), site: "example.com", allowed: false), session: claude.session)
    store.record(grant(.always, key: "codex", everySite: true), session: claude.session)
    for (key, name) in [("gemini-cli", "Gemini CLI"), ("amp", "Amp")] {
      store.record(AgentGrant(agentKey: key, agentName: name, site: "github.com", scope: .always, allowed: true), session: claude.session)
    }
    store.removeAll(agentKey: "gemini-cli")
    store.removeAll(agentKey: "amp")
    let words = AgentAccessView.rows(store.byAgent.flatMap(\.grants)).map { "\($0.title): \(AgentAccessView.subtitle($0, showingAgent: true))" }
    XCTAssertEqual(words, ["example.com: Claude Code · Access · Not allowed this session", "github.com: Claude Code · Access",
                           "Every site: Codex · Access"], "Always goes without saying")
    @MainActor func says(_ grants: AgentGrant..., agent: Bool = false) -> [String] {
      AgentAccessView.rows(grants).map { AgentAccessView.subtitle($0, showingAgent: agent) }
    }
    XCTAssertEqual(says(grant(.always, key: "codex", everySite: true)), ["Access"], "one agent chosen: what the row covers")
    XCTAssertEqual(says(grant(.session(claude.session), key: "codex"), agent: true), ["Codex · Access · This session"])
    XCTAssertEqual(says(grant(.session(claude.session), everySite: true)), ["Access · This session"])
    XCTAssertEqual(says(grant(.once(claude.session, until: Date()), kind: .tools)), ["Tools · Next command only"])
    XCTAssertEqual(says(grant(.session(claude.session)), grant(.always, kind: .tools), agent: true), ["Claude Code · Access · This session, Tools"],
                   "each answer's own limit when they differ")
    XCTAssertEqual(says(grant(.always), grant(.session(claude.session), kind: .tools)), ["Access, Tools · This session"])
    XCTAssertEqual(says(grant(.session(claude.session)), grant(.session(claude.session), kind: .tools)), ["Access, Tools · This session"],
                   "a limit both hold, said once")
    XCTAssertEqual(says(grant(.always), grant(.always, key: "codex", kind: .tools)), ["Access", "Tools"], "another agent's own row")
    XCTAssertEqual(AgentAccessView.actionTitle(picked: 0, agentName: nil), "Remove all answers")
    XCTAssertEqual(AgentAccessView.actionTitle(picked: 0, agentName: "Codex"), "Remove Codex's answers")
    XCTAssertEqual(AgentAccessView.actionTitle(picked: 1, agentName: "Codex"), "Remove 1 answer")
    XCTAssertEqual(AgentAccessView.actionTitle(picked: 3, agentName: nil), "Remove 3 answers")
    // Under the AI tab, or Advanced in a build without AI.
    let host: PreferencesCategory = DewExtras.hasPrivateFeatures ? .dewAgent : .advanced
    XCTAssertTrue(PreferencesCategory.agentAccess.isSameTab(as: host), "Agent access is under \(host.name)")
    XCTAssertFalse(PreferencesCategory.agentAccess.isSameTab(as: host == .dewAgent ? .advanced : .dewAgent))
    XCTAssertFalse(PreferencesCategory.allCases.contains(.agentAccess), "not a tab of its own")
  }

  func testAnswersAreKeptInTheProfileAndRemovable() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("agent-grants-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let store = makeStore(file: file)
    store.record(grant(.always), session: claude.session)
    store.record(grant(.session(claude.session), site: "example.com"), session: claude.session)
    store.record(grant(.always, key: "codex"), session: claude.session)
    let reopened = makeStore(file: file)
    XCTAssertEqual(reopened.grants.count, 3)
    XCTAssertEqual(reopened.access(for: claude, site: "example.com"), .allowed, "a session's answer outlives a Dew relaunch")
    XCTAssertEqual(reopened.byAgent.map(\.agentKey), ["claude-code", "codex"])
    reopened.removeAll(agentKey: "claude-code")
    XCTAssertEqual(makeStore(file: file).grants.map(\.agentKey), ["codex"])
    let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
    XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
  }
}

/// The seal's Keychain token, held in memory.
private final class SealTokenMemory: DewTokenStore, @unchecked Sendable {
  var value: String?
  func load() -> String? { value }
  func save(_ token: String) throws { value = token }
  func delete() { value = nil }
}
