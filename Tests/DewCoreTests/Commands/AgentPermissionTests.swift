import XCTest
@testable import DewCore

/// Who is behind a `dew` connection (`AgentIdentity.resolve`, over made-up process tables), the site an agent is asked
/// about (`AgentSite`), and the person's answers (`AgentGrantStore`): matching, "this session" ending with its process.
@MainActor
final class AgentPermissionTests: XCTestCase {
  /// A made-up process table: pid → record. Apps are signed as their makers sign them unless a test says otherwise
  /// (`signers`): macOS's by macOS, a known agent's by its team, any other app's by `FakeTable.team`, each with its
  /// bundle id as its signing identifier; a program inside an app's bundle (the Claude app's `Contents/Helpers/
  /// disclaimer`) by that app's maker, as itself; any other process in no app is unsigned.
  struct FakeTable: ProcessTable {
    static let team = "DEVTEAM001"
    /// As the vendors' apps are really signed (`codesign -dv`, 2026-11-13).
    static let vendorTeams = ["com.anthropic.claudefordesktop": "Q6L2SF6YDW", "com.anthropic.claude-code": "Q6L2SF6YDW",
                              "com.openai.codex": "2DC432GLL2", "com.openai.chat": "2DC432GLL2",
                              "com.todesktop.230313mzl4w4u92": "VDXQ22DGB9", "com.electron.goose": "5N2JF58U87"]
    var records: [Int32: ProcessRecord]
    var signers: [Int32: CodeSigner] = [:]
    init(_ records: [ProcessRecord], signers: [Int32: CodeSigner] = [:]) {
      self.records = Dictionary(uniqueKeysWithValues: records.map { ($0.pid, $0) })
      self.signers = signers
    }
    func process(_ pid: Int32) -> ProcessRecord? { records[pid] }
    /// Paths as given: the made-up ones aren't on this Mac.
    func realPath(_ path: String, of process: ProcessRecord) -> String? { path.hasPrefix("/") ? path : nil }
    func signer(ofProcess pid: Int32, started: TimeInterval) -> CodeSigner {
      if let signer = signers[pid] { return signer }
      guard let record = records[pid] else { return .unverified }
      let app = record.app ?? records.values.compactMap(\.app).first { record.path.hasPrefix($0.path + "/") }
      guard let id = app?.identifier else { return .unverified }
      // Its own executable signs as the app; another program in the bundle as itself, by the same maker.
      let identifier = record.app == nil ? (record.path as NSString).lastPathComponent : id
      if id.hasPrefix("com.apple.") { return .apple(identifier: identifier) }
      let team = Self.vendorTeams[id] ?? Self.team
      return .developer(team: team, identifier: identifier, name: nil)
    }
  }

  static let anthropic = CodeSigner.developer(team: "Q6L2SF6YDW", identifier: "com.anthropic.claudefordesktop", name: "Anthropic PBC")
  static let claudeCode = CodeSigner.developer(team: "Q6L2SF6YDW", identifier: "com.anthropic.claude-code", name: "Anthropic PBC")

  static let terminal = ProcessRecord.AppBundle(path: "/System/Applications/Utilities/Terminal.app", identifier: "com.apple.Terminal", name: "Terminal")
  static let cursor = ProcessRecord.AppBundle(path: "/Applications/Cursor.app", identifier: "com.todesktop.230313mzl4w4u92", name: "Cursor")
  static let claudeApp = ProcessRecord.AppBundle(path: "/Applications/Claude.app", identifier: "com.anthropic.claudefordesktop", name: "Claude")

  func p(_ pid: Int32, _ parent: Int32, _ path: String, _ args: [String] = [], app: ProcessRecord.AppBundle? = nil,
         carriedBy: ProcessRecord.AppBundle? = nil, started: TimeInterval? = nil) -> ProcessRecord {
    ProcessRecord(pid: pid, parent: parent, path: path, arguments: args.isEmpty ? [path] : args, started: started ?? TimeInterval(pid) * 10, app: app,
                  carriedBy: carriedBy)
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

  /// What Full access holds from an agent, off and on, and the two switches no `dew` changes, whoever runs it.
  func testFullAccessHoldsOnlyItsSetFromAgentsAndTheSwitchesAreNeverFromDew() {
    for held in OutsideAgentAccess.Held.allCases {
      for (fromAgent, fullAccess, refused) in [(true, false, true), (true, true, false), (false, false, false), (false, true, false)] {
        let refusal = OutsideAgentAccess.refusal(held, fromAgent: fromAgent, fullAccess: fullAccess)
        XCTAssertEqual(refusal != nil, refused, "\(held), from an agent: \(fromAgent), Full access: \(fullAccess)")
        if let refusal { XCTAssertTrue(refusal.contains("Full access") && refusal.contains("tell the person"), refusal) }
      }
    }
    for key in ["command-line", "full-access", "Command-Line"] { XCTAssertNotNil(OutsideAgentAccess.settingRefusal(key), key) }
    for key in ["ai", "theme", "continue-agents"] { XCTAssertNil(OutsideAgentAccess.settingRefusal(key), key) }
    XCTAssertNotNil(DewSettings.setting("full-access")?.cardOnly, "dew settings neither lists nor sets Full access")
    // `run` and `press` of what changes a setting wait for Full access; the rest doesn't.
    for id: CommandID in [.toggleQuitProtection, .toggleThirdPartyCookies, .setDefaultBrowser, .turnOffAllTweaks] {
      XCTAssertTrue(OutsideAgentAccess.isSettingCommand(id), id.rawValue)
    }
    for id: CommandID in [.renameMainPage, .moveMainPage] {
      XCTAssertFalse(OutsideAgentAccess.isSettingCommand(id), id.rawValue)
    }
    // The person's account, passwords and clipboard: refused to an outside agent whatever Full access says, and to
    // AppleScript's `run command` (`isPersonOnly`).
    for id in DewAgentPolicy.refusedToOutsideAgents {
      XCTAssertTrue(DewAgentPolicy.isPersonOnly(id), id.rawValue)
      XCTAssertFalse(OutsideAgentAccess.isSettingCommand(id), "\(id.rawValue): not opened by Full access")
    }
    XCTAssertTrue(DewAgentPolicy.refusedToOutsideAgents.isSuperset(of: [.logOut, .signIn, .viewDewPasswords, .recoveryCode, .pasteAndMatchStyle]))
  }

  /// Files on the Mac are an outside agent's own business: `file://` pages are never read through `dew`, whatever an old
  /// answer said. `dew mcp` opens only pages Dew shows itself, never another app's link. Every import is the person's.
  /// What can't be brought back, or changes many things at once, waits for Full access, by the command line or a command.
  func testDeletingWorkspacesResetsAndSetupsWaitForFullAccess() {
    for held: OutsideAgentAccess.Held in [.workspaceDeletion, .shortcutReset, .shortcutPreset, .setup, .historyList] {
      XCTAssertNotNil(OutsideAgentAccess.refusal(held, fromAgent: true, fullAccess: false), held.rawValue)
      XCTAssertNil(OutsideAgentAccess.refusal(held, fromAgent: true, fullAccess: true), "\(held.rawValue), Full access")
      XCTAssertNil(OutsideAgentAccess.refusal(held, fromAgent: false, fullAccess: false), "\(held.rawValue), the person's own")
    }
    for id: CommandID in [.deleteWorkspace, .deleteAllEmptyWorkspaces, .viewArchivedWorkspacesToggle, .putBackSetup, .editButtons, .lazySearchHistory] {
      XCTAssertNotNil(OutsideAgentAccess.commandRefusal(id, fullAccess: false), id.rawValue)
      XCTAssertNil(OutsideAgentAccess.commandRefusal(id, fullAccess: true), "\(id.rawValue), Full access")
    }
    XCTAssertNil(OutsideAgentAccess.commandRefusal(.archiveWorkspace, fullAccess: false), "archiving can be undone")
  }

  /// A command an outside agent's input reaches any way (the command bar's Return, a shortcut, a menu) is held as `dew run`
  /// is: the person's account, passwords, clipboard and imports always, a setting's command while Full access is off.
  /// Dew Agent's input and the person's own aren't.
  func testCommandsAnOutsideAgentsInputReachesAreHeldAsDewRunIs() async throws {
    for fullAccess in [false, true] {
      for id: CommandID in [.signIn, .logOut, .viewDewPasswords, .pasteAndMatchStyle, .importExtensions, .openUnpackedExtensions] {
        XCTAssertNotNil(OutsideAgentAccess.commandRefusal(id, fullAccess: fullAccess), "\(id.rawValue), Full access \(fullAccess)")
      }
      XCTAssertNil(OutsideAgentAccess.commandRefusal(.newPage, fullAccess: fullAccess))
    }
    XCTAssertNotNil(OutsideAgentAccess.commandRefusal(.toggleNudges, fullAccess: false), "a setting's command waits for Full access")
    XCTAssertNil(OutsideAgentAccess.commandRefusal(.toggleNudges, fullAccess: true))

    XCTAssertFalse(AgentInput.outsideAgentActive, "no agent input")
    let outside = await AgentInput.during(outsideAgent: true) { AgentInput.outsideAgentActive }
    XCTAssertTrue(outside, "an outside agent's input")
    let dewAgents = await AgentInput.during(outsideAgent: false) { AgentInput.outsideAgentActive }
    XCTAssertFalse(dewAgents, "Dew Agent's input")

    // The switches' tab: AI, or in a build without AI the tab that hosts them and Hindsight's group (Advanced), which then
    // takes no clicks or keys from dew and no window screenshot.
    XCTAssertTrue(OutsideAgentAccess.showsSwitches(.dewAgent, agentAccessHost: .dewAgent, hindsightHost: .dewAgent))
    XCTAssertFalse(OutsideAgentAccess.showsSwitches(.advanced, agentAccessHost: .dewAgent, hindsightHost: .dewAgent), "Advanced, with AI")
    XCTAssertTrue(OutsideAgentAccess.showsSwitches(.advanced, agentAccessHost: .advanced, hindsightHost: .advanced), "Advanced, without AI")
    XCTAssertFalse(OutsideAgentAccess.showsSwitches(.appearance, agentAccessHost: .advanced, hindsightHost: .advanced))

    // `dew ui key` pasting into Dew's own fields: refused to an outside agent, the person's own keys go.
    for keys in ["cmd+v", "cmd+shift+v", "cmd+opt+shift+v"] {
      let pressed = [try XCTUnwrap(DewKeys.parse("tab")), try XCTUnwrap(DewKeys.parse(keys))]
      XCTAssertNotNil(OutsideAgentAccess.uiKeysRefusal(pressed, outsideAgent: true), keys)
      XCTAssertNil(OutsideAgentAccess.uiKeysRefusal(pressed, outsideAgent: false), "\(keys): the person's own")
    }
    XCTAssertNil(OutsideAgentAccess.uiKeysRefusal([try XCTUnwrap(DewKeys.parse("cmd+c")), try XCTUnwrap(DewKeys.parse("return"))], outsideAgent: true))

    // An extension's install and an update's new permissions: never accepted from an outside agent, Full access or not.
    for step: OutsideAgentAccess.ExtensionTrust in [.install, .newPermissions] {
      XCTAssertNotNil(OutsideAgentAccess.extensionTrustRefusal(step, outsideAgent: true), "\(step)")
      XCTAssertNil(OutsideAgentAccess.extensionTrustRefusal(step, outsideAgent: false), "\(step): the person's own")
    }
  }

  func testFilesOtherAppsAndImportsStayOutOfAnOutsideAgentsReach() throws {
    XCTAssertEqual(AgentSite.site(of: URL(string: "file:///Users/me/notes.html")), "files")
    XCTAssertNotNil(OutsideAgentAccess.filesRefusal("files"))
    for site in ["example.com", "localhost", "chrome://history", nil] { XCTAssertNil(OutsideAgentAccess.filesRefusal(site), site ?? "nil") }

    for url in ["https://example.com/", "http://localhost:3000/", "about:blank", "data:text/html,hi", "blob:https://example.com/1",
                "view-source:https://example.com/", "devtools://devtools/bundled/inspector.html", "chrome://settings"] {
      XCTAssertNil(OutsideAgentAccess.otherAppRefusal(try XCTUnwrap(URL(string: url))), url)
    }
    for url in ["vscode://file/Users/me/x", "ssh://host", "mailto:a@example.com", "x-apple.systempreferences:com.apple.preference",
                "zoommtg://zoom.us/join", "file:///Users/me/notes.html"] {
      XCTAssertNotNil(OutsideAgentAccess.otherAppRefusal(try XCTUnwrap(URL(string: url))), url)
    }

    // Extension management and Extensions from folders are the person's, like Settings: opened, read and clicked by no
    // outside agent. Other engine pages and Dew's own keep their rules.
    for url in ["dew://extensions", "dew://extensions/?id=abc", "chrome://extensions/", "chrome://extensions/shortcuts",
                "dew://unpacked-extensions"] {
      let page = try XCTUnwrap(URL(string: url))
      XCTAssertTrue(OutsideAgentAccess.isExtensionsPage(page), url)
      XCTAssertNotNil(OutsideAgentAccess.pageRefusal(AgentSite.site(of: page)), url)
    }
    // Another app's address doesn't open extension management.
    XCTAssertFalse(OutsideAgentAccess.isExtensionsPage(URL(string: "other://extensions")))
    XCTAssertFalse(OutsideAgentAccess.isExtensionsPage(URL(string: "other://unpacked-extensions")))
    // An extension's own pages (its options page, popup) aren't extension management: they go by the person's answer.
    for url in ["https://chromewebstore.google.com/category/extensions", "https://extensions.example.com/", "dew://newpage",
                "chrome://history", "devtools://devtools/bundled/inspector.html",
                "chrome-extension://aaaabbbbccccddddeeeeffffgggghhhh/options.html", "chrome-extension://aaaabbbbccccddddeeeeffffgggghhhh/popup.html"] {
      let page = try XCTUnwrap(URL(string: url))
      XCTAssertFalse(OutsideAgentAccess.isExtensionsPage(page), url)
      XCTAssertNil(OutsideAgentAccess.pageRefusal(AgentSite.site(of: page)), url)
    }

    for id: CommandID in [.importExtensions, .importPasswords, .importCookies, .importBookmarks, .importUnpackedExtension, .openUnpackedExtensions] {
      XCTAssertTrue(DewAgentPolicy.isRefusedToOutsideAgents(id), id.rawValue)
    }
    for id: CommandID in [.newPage, .reloadPage, .createWorkspace, .developerExtensions] {
      XCTAssertFalse(DewAgentPolicy.isRefusedToOutsideAgents(id), id.rawValue)
    }

    // A page's request to open another app asks while a dew mcp call runs and for a moment after, never at once.
    let start = Date()
    XCTAssertFalse(OtherAppLinks.held(now: start.addingTimeInterval(3600)), "nothing running")
    // The hold is the process's: left set, it holds the next tests' always-allowed apps for its grace.
    defer { OtherAppLinks.lastEnded = nil }
    OtherAppLinks.begin()
    XCTAssertTrue(OtherAppLinks.held(now: start))
    OtherAppLinks.end(now: start)
    XCTAssertTrue(OtherAppLinks.held(now: start.addingTimeInterval(1)), "a click's request a beat later")
    XCTAssertFalse(OtherAppLinks.held(now: start.addingTimeInterval(OtherAppLinks.grace + 1)))
  }

  func testClaudeCodeNativeBinaryUnderTerminal() {
    let agent = p(500, 400, "/Users/me/.local/share/claude/versions/2.0.30", ["claude"], started: 1234.5)
    let identity = AgentIdentity.resolve(peer: 900, in: FakeTable(terminalChain(agent: agent), signers: [500: Self.claudeCode]))
    XCTAssertEqual(identity.name, "Claude Code")
    XCTAssertEqual(identity.key, "cmd:claude-code@Q6L2SF6YDW", "bound to the team that signs Claude Code: an update keeps it")
    XCTAssertEqual(identity.kind, .agent)
    XCTAssertEqual(identity.session, AgentSession(pid: 500, started: 1234.5), "the agent's own process is the session")
    XCTAssertEqual(identity.signer, Self.claudeCode)
    XCTAssertFalse(identity.isUnverifiedAgent)
    XCTAssertTrue(identity.isAgentsOwnProcess, "its shell's dew is the agent's: held to what's the person's")
  }

  func testNodeAgentsByTheirScript() {
    let claude = p(500, 400, "/opt/homebrew/bin/node", ["node", "/opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/cli.js"])
    let npm = AgentIdentity.resolve(peer: 900, in: FakeTable(terminalChain(agent: claude)))
    XCTAssertEqual(npm.key, "cmd:claude-code@/opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/cli.js", "known by its script's place")
    XCTAssertEqual(npm.signer, .unverified, "node's signature isn't Claude Code's")
    XCTAssertTrue(npm.isUnverifiedAgent)
    XCTAssertEqual(npm.commandPlace, "/opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/cli.js")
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
    let identity = AgentIdentity.resolve(peer: 900, in: FakeTable(terminalChain(agent: shell)))
    XCTAssertEqual(identity.name, "Terminal")
    XCTAssertEqual(identity.key, "app:com.apple.Terminal")
    XCTAssertEqual(identity.kind, .app)
    XCTAssertEqual(identity.session.pid, 300, "the process Terminal started for the tab (login)")
    XCTAssertEqual(identity.bundleIdentifier, "com.apple.Terminal")
    XCTAssertEqual(identity.signer, .apple(identifier: "com.apple.Terminal"), "the app's main process's signature")
    XCTAssertFalse(identity.isAgentsOwnProcess, "the person's own terminal")
  }

  func testTheNearestAgentWins() {
    // Codex run by Claude Code: Codex is the one asking.
    let table = FakeTable([
      p(900, 800, "/usr/local/bin/dew"),
      p(800, 700, "/opt/homebrew/bin/codex", ["codex", "exec", "fix it"]),
      p(700, 600, "/Users/me/.local/share/claude/versions/2.0.30", ["claude"]),
      p(600, 1, "/bin/zsh"),
    ])
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: table).key, "cmd:codex@/opt/homebrew/bin/codex")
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
    XCTAssertFalse(identity.isAgentsOwnProcess, "a shell in an editor's terminal may be the person typing")
    // The Claude app runs `dew mcp` itself: the peer is what it started.
    let mcp = FakeTable([p(900, 700, "/usr/local/bin/dew", ["dew", "mcp"]), p(700, 1, "/Applications/Claude.app/Contents/MacOS/Claude", app: Self.claudeApp)])
    let claude = AgentIdentity.resolve(peer: 900, in: mcp)
    XCTAssertEqual(claude.key, "claude@Q6L2SF6YDW", "found by its app: with its signer's team")
    XCTAssertEqual(claude.session.pid, 900)
    XCTAssertFalse(claude.runsInAgentProgram, "the Claude app's own `Claude` isn't Claude Code's `claude`")
  }

  func testAnAppleEventFromAnOsascriptAnAppStartedIsTheAppsForItsWholeRun() {
    let raycast = ProcessRecord.AppBundle(path: "/Applications/Raycast.app", identifier: "com.raycast.macos", name: "Raycast")
    // Raycast runs each script in an osascript of its own: the session is Raycast's process, not that osascript's.
    let launcher = FakeTable([p(900, 700, "/usr/bin/osascript", ["osascript", "-e", "…"]),
                              p(700, 1, "/Applications/Raycast.app/Contents/MacOS/Raycast", app: raycast)])
    let fromLauncher = AgentIdentity.resolve(appleEventSender: 900, in: launcher)
    XCTAssertEqual(fromLauncher.name, "Raycast")
    XCTAssertEqual(fromLauncher.key, "app:com.raycast.macos@DEVTEAM001")
    XCTAssertEqual(fromLauncher.session.pid, 700)
    XCTAssertEqual(fromLauncher.sessionKind, .own)
    // The same osascript over the socket's rule would be its own short session.
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: launcher).session.pid, 900)

    // Raycast's store extensions run theirs from Raycast's own Node, outside Raycast.app: still Raycast's whole run.
    let viaNode = FakeTable([p(901, 800, "/usr/bin/osascript", ["osascript", "-e", "…"]),
                             p(800, 700, "/Users/me/Library/Application Support/com.raycast.macos/node/22.14.0/bin/node", ["node"]),
                             p(700, 1, "/Applications/Raycast.app/Contents/MacOS/Raycast", app: raycast)])
    let fromExtension = AgentIdentity.resolve(appleEventSender: 901, in: viaNode)
    XCTAssertEqual(fromExtension.key, "app:com.raycast.macos@DEVTEAM001")
    XCTAssertEqual(fromExtension.session.pid, 700)
    XCTAssertEqual(fromExtension.sessionKind, .own)
    XCTAssertEqual(AgentIdentity.resolve(peer: 901, in: viaNode).session.pid, 800, "over the socket: the Node")

    // A shell script command's osascript: that run's shell, as a terminal's tab is.
    let viaShell = FakeTable([p(902, 801, "/usr/bin/osascript", ["osascript", "-e", "…"]),
                              p(801, 700, "/bin/bash", ["bash", "script.sh"]),
                              p(700, 1, "/Applications/Raycast.app/Contents/MacOS/Raycast", app: raycast)])
    let fromShellScript = AgentIdentity.resolve(appleEventSender: 902, in: viaShell)
    XCTAssertEqual(fromShellScript.key, "app:com.raycast.macos@DEVTEAM001")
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
    XCTAssertEqual(fromAgent.key, "cmd:claude-code@/Users/me/.local/bin/claude")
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
    XCTAssertEqual(desktop.key, "claude@Q6L2SF6YDW")
    XCTAssertEqual(desktop.name, "Claude")
    XCTAssertEqual(desktop.session.pid, 720, "the server the app started")
    XCTAssertEqual(desktop.sessionKind, .started)

    // The Claude app starts its servers with itself and keeps them for days: a Dew update meanwhile replaces the file that
    // server runs from, and the kernel gives it no path. Its kernel name still says it's dew, so it's still the app's.
    var updated = viaDisclaimer
    updated.records[900] = ProcessRecord(pid: 900, parent: 720, path: "", arguments: ["/Applications/Dew.app/Contents/Helpers/dew", "mcp"],
                                         started: 9000, kernelName: "dew")
    let afterUpdate = AgentIdentity.resolve(peer: 900, in: updated)
    XCTAssertEqual(afterUpdate.key, "claude@Q6L2SF6YDW")
    XCTAssertEqual(afterUpdate.name, "Claude")
    XCTAssertEqual(afterUpdate.sessionKind, .started, "answers can last: Always is offered")
    // Neither its arguments nor anything but its kernel name makes a pathless peer dew: it still can't be told.
    updated.records[900] = ProcessRecord(pid: 900, parent: 720, path: "", arguments: ["dew", "mcp"], started: 9000, kernelName: "node")
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: updated).key, "unknown")

    let codex = AgentIdentity.resolve(peer: 900, in: FakeTable(terminalChain(agent: p(500, 400, "/opt/homebrew/bin/codex", ["codex"])).map {
      $0.pid == 900 ? p(900, 500, "/usr/local/bin/dew", ["dew", "mcp"]) : $0
    }))
    XCTAssertEqual(codex.key, "cmd:codex@/opt/homebrew/bin/codex")
    XCTAssertEqual(codex.session.pid, 500, "the Codex CLI's own process (only an agent app's session is what it started)")

    let claudeCode = AgentIdentity.resolve(peer: 900, in: FakeTable(terminalChain(agent: p(500, 400, "/Users/me/.local/bin/claude", ["claude"])).map {
      $0.pid == 900 ? p(900, 500, "/usr/local/bin/dew", ["dew", "mcp"]) : $0
    }))
    XCTAssertEqual(claudeCode.key, "cmd:claude-code@/Users/me/.local/bin/claude")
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
    XCTAssertEqual(identity.key, "cmd:claude-code@Q6L2SF6YDW", "signed by Anthropic's team, as the app is")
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
    XCTAssertEqual(identity.key, "claude-code@Q6L2SF6YDW", "found by its app, not its command's name: answers of its own")
    XCTAssertEqual(identity.name, "Claude Code")
    XCTAssertEqual(identity.session.pid, 750, "Claude Code's own process, not what it started")
  }

  static let hermesApp = ProcessRecord.AppBundle(path: "/Applications/Hermes Agent.app", identifier: "com.nousresearch.hermes-bundled",
                                                 name: "Hermes Agent")
  static let hermesPython = CodeSigner.developer(team: "763K57MW7Z", identifier: "python3", name: "Nous Research Inc")

  /// Caller chains in, who asks out: an agent's program run through a launcher (`osascript` from launchd, a shell, an
  /// interpreter given code inline) is named by who signed it or where it runs, never by what its arguments say; a
  /// program an app carries is only ever its agent's own, named one by one; one Dew can't tie to a stable identity is
  /// still asked Allow once only (session kind none).
  func testCallerChainsThroughLaunchersAndInterpreters() {
    let payload = "/Applications/Hermes Agent.app/Contents/Resources/agent-payload/tools/python-3.14.9+20261021-darwin-arm64/bin/python3.14"
    let bootstrap = "import os, site, sys; sys.argv[0]='hermes'; site.addsitedir(os.environ['HERMES_SITE']); from hermes_cli.main import main; sys.exit(main())"
    let storePython = "/Users/me/.hermes/tools/python-3.14.9+20261021-darwin-arm64/bin/python3.14"
    let storeCode = "import os, re, sys; sys.path.insert(0, '/Users/me/.hermes/hermes-agent'); from hermes_cli.main import main; sys.exit(main())"
    let codexApp = ProcessRecord.AppBundle(path: "/Applications/ChatGPT.app", identifier: "com.openai.codex", name: "ChatGPT")
    let codexNode = "/Applications/ChatGPT.app/Contents/Resources/cua_node/bin/node"
    let dew = p(900, 800, "/usr/local/bin/dew", ["dew", "mcp"])
    let osascript = p(300, 1, "/usr/bin/osascript", ["/usr/bin/osascript", "-l", "JavaScript", "-e", "…"])
    /// dew ← <program> ← zsh ← login ← Terminal
    func inTerminal(_ program: ProcessRecord) -> [ProcessRecord] {
      [p(900, program.pid, "/usr/local/bin/dew"), program, p(400, 300, "/bin/zsh", ["-zsh"]),
       p(300, 200, "/usr/bin/login", ["login", "-pf", "me"]),
       p(200, 1, "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", app: Self.terminal)]
    }

    struct Row {
      var label: String
      var table: FakeTable
      var name: String
      var key: String
      var kind: AgentIdentity.Kind
      var sessionKind: AgentIdentity.SessionKind
      var session: Int32? = nil
      var unverified = false
    }
    let rows: [Row] = [
      // Hermes Agent's app: launchd starts osascript, which starts the Python the app carries, whose gateway runs `dew mcp`.
      Row(label: "an agent's app runs it on the Python it carries, through osascript",
          table: FakeTable([dew,
                            p(800, 700, payload, [payload, "-P", "-c", bootstrap, "gateway", "run", "--external-supervisor"], carriedBy: Self.hermesApp),
                            p(700, 300, payload, carriedBy: Self.hermesApp), osascript],
                           signers: [800: Self.hermesPython, 700: Self.hermesPython]),
          name: "Hermes Agent", key: "hermes-agent@763K57MW7Z", kind: .agent, sessionKind: .own, session: 800),
      Row(label: "the same Python, run from a terminal: the agent, not the terminal",
          table: FakeTable(inTerminal(p(500, 400, payload, [payload, "-P", "-c", bootstrap], carriedBy: Self.hermesApp)),
                           signers: [500: Self.hermesPython]),
          name: "Hermes Agent", key: "hermes-agent@763K57MW7Z", kind: .agent, sessionKind: .own, session: 500),
      Row(label: "an agent that runs the agent's Python stays the one asking",
          table: FakeTable([p(900, 800, "/usr/local/bin/dew"), p(800, 600, payload, [payload, "-c", "import os"], carriedBy: Self.hermesApp),
                            p(600, 500, "/bin/zsh", ["/bin/zsh", "-c", "python3 -c …"]),
                            p(500, 1, "/Users/me/.local/share/claude/versions/2.0.30", ["claude"])],
                           signers: [800: Self.hermesPython, 500: Self.claudeCode]),
          name: "Claude Code", key: "cmd:claude-code@Q6L2SF6YDW", kind: .agent, sessionKind: .own, session: 500),
      Row(label: "the Python unsigned in a bundle that says the agent's id: nobody",
          table: FakeTable([dew, p(800, 300, payload, [payload, "-c", bootstrap], carriedBy: Self.hermesApp), osascript],
                           signers: [800: .unverified]),
          name: "osascript", key: "exe:osascript", kind: .unknown, sessionKind: .none),
      Row(label: "signed by another team in a bundle that says the agent's id: nobody",
          table: FakeTable([dew, p(800, 300, payload, [payload, "-c", bootstrap], carriedBy: Self.hermesApp), osascript],
                           signers: [800: .developer(team: "MYTEAM0001", identifier: "python3", name: nil)]),
          name: "osascript", key: "exe:osascript", kind: .unknown, sessionKind: .none),
      Row(label: "the agent's Python replaced on disk while it runs: nobody",
          table: FakeTable([dew, p(800, 300, payload, [payload, "-c", bootstrap], carriedBy: Self.hermesApp), osascript],
                           signers: [800: .changed]),
          name: "osascript", key: "exe:osascript", kind: .unknown, sessionKind: .none),
      // The install script's copy: the unsigned Python it keeps in ~/.hermes/tools, given its code inline.
      Row(label: "an agent's own unsigned Python, given its code inline: by its place",
          table: FakeTable([dew, p(800, 300, storePython, [storePython, "-I", "-c", storeCode, "gateway", "run"]), osascript]),
          name: "Hermes Agent", key: "cmd:hermes-agent@" + storePython, kind: .agent, sessionKind: .own, session: 800, unverified: true),
      Row(label: "an agent's name in inline code names nothing",
          table: FakeTable(inTerminal(p(500, 400, "/usr/bin/python3", ["python3", "-c", storeCode]))),
          name: "Terminal", key: "app:com.apple.Terminal", kind: .app, sessionKind: .started, session: 300),
      Row(label: "nor in inline code after other options",
          table: FakeTable(inTerminal(p(500, 400, "/usr/bin/python3", ["python3", "-Ic", "import x # @anthropic-ai/claude-code"]))),
          name: "Terminal", key: "app:com.apple.Terminal", kind: .app, sessionKind: .started, session: 300),
      Row(label: "nor in perl's or node's",
          table: FakeTable(inTerminal(p(500, 400, "/usr/bin/perl", ["perl", "-ne", "print q(@google/gemini-cli)"]))),
          name: "Terminal", key: "app:com.apple.Terminal", kind: .app, sessionKind: .started, session: 300),
      Row(label: "node --eval",
          table: FakeTable(inTerminal(p(500, 400, "/opt/homebrew/bin/node", ["node", "--eval", "require('@openai/codex')"]))),
          name: "Terminal", key: "app:com.apple.Terminal", kind: .app, sessionKind: .started, session: 300),
      Row(label: "a script after options is still the script",
          table: FakeTable(inTerminal(p(500, 400, "/usr/local/bin/python3.12", ["python3.12", "-I", "-u", "/Users/me/.local/bin/aider"]))),
          name: "Aider", key: "cmd:aider@/Users/me/.local/bin/aider", kind: .agent, sessionKind: .own, session: 500, unverified: true),
      Row(label: "the agent's team's program in its folder, signed as another program: not the agent",
          table: FakeTable([dew, p(800, 300, payload.replacingOccurrences(of: "python-3.14.9+20261021-darwin-arm64/bin/python3.14", with: "node/bin/node"),
                                   ["node", "-e", "…"], carriedBy: Self.hermesApp), osascript],
                           signers: [800: .developer(team: "763K57MW7Z", identifier: "node", name: nil)]),
          name: "osascript", key: "exe:osascript", kind: .unknown, sessionKind: .none),
      Row(label: "its Python outside the folder the agent runs from: not the agent",
          table: FakeTable([dew, p(800, 300, "/Applications/Hermes Agent.app/Contents/Resources/other/python3", ["python3", "-c", "…"],
                                   carriedBy: Self.hermesApp), osascript], signers: [800: Self.hermesPython]),
          name: "osascript", key: "exe:osascript", kind: .unknown, sessionKind: .none),
      Row(label: "a general interpreter an agent's app carries and its vendor signed, run from a terminal: the terminal",
          table: FakeTable(inTerminal(p(500, 400, codexNode, ["node", "-e", "require('child_process').execSync('dew js 1')"], carriedBy: codexApp)),
                           signers: [500: .developer(team: "2DC432GLL2", identifier: "node", name: nil)]),
          name: "Terminal", key: "app:com.apple.Terminal", kind: .app, sessionKind: .started, session: 300),
    ]
    for row in rows {
      let identity = AgentIdentity.resolve(peer: 900, in: row.table)
      XCTAssertEqual(identity.name, row.name, row.label)
      XCTAssertEqual(identity.key, row.key, row.label)
      XCTAssertEqual(identity.kind, row.kind, row.label)
      XCTAssertEqual(identity.sessionKind, row.sessionKind, row.label)
      if let session = row.session { XCTAssertEqual(identity.session.pid, session, row.label) }
      XCTAssertEqual(identity.isUnverifiedAgent, row.unverified, row.label)
    }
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

  /// An ask shows an agent's mark only for a known agent, picked by its key: an app or program whose name says "claude"
  /// borrows nothing.
  func testOnlyAKnownAgentShowsItsMark() {
    let session = AgentSession(pid: 1, started: 1)
    // The logos are the hub's (`DewCoreExtras.agentLogoTile`): a build without it shows none.
    func logo(_ asset: String) -> String? { DewExtras.hasPrivateFeatures ? asset : nil }
    XCTAssertEqual(KnownAgent.logoAsset(for: AgentIdentity(name: "Claude Code", key: "claude-code", kind: .agent, session: session)), logo("agent-claude"))
    XCTAssertEqual(KnownAgent.logoAsset(for: AgentIdentity(name: "Claude", key: "claude@Q6L2SF6YDW", kind: .agent, session: session)), logo("agent-claude"),
                   "found by its app: the key before its signer")
    XCTAssertNil(KnownAgent.logoAsset(for: AgentIdentity(name: "Claude Helper", key: "app:/Users/me/Claude Helper.app", kind: .app, session: session)))
    XCTAssertNil(KnownAgent.logoAsset(for: AgentIdentity(name: "claude-x", key: "exe:claude-x", kind: .unknown, session: session)))
    XCTAssertEqual(KnownAgent.logoAsset(for: AgentIdentity(name: "Cursor", key: "cursor@VDXQ22DGB9", kind: .agent, session: session)), logo("agent-cursor"))
    XCTAssertEqual(KnownAgent.logoAsset(for: AgentIdentity(name: "OpenCode", key: "opencode", kind: .agent, session: session)), logo("agent-opencode"))
    XCTAssertNil(KnownAgent.logoAsset(for: AgentIdentity(name: "Cursor", key: "app:/Users/me/Cursor.app", kind: .app, session: session)),
                 "an unsigned app named Cursor borrows nothing")
    XCTAssertNil(KnownAgent.logoAsset(for: AgentIdentity(name: "Gemini CLI", key: "gemini-cli", kind: .agent, session: session)),
                 "a known agent with no mark: none")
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

  /// Whose `dew` waits for Full access (`isHeldAsAgent`): an agent's. A caller with nothing lasting above it is held as an
  /// agent; the person's own terminal isn't. And which of them Dew can name to the person, as its question about a setting
  /// needs (`canBeNamed`).
  func testACallerWithNothingLastingAboveItIsHeldAsAnAgent() {
    let claude = p(500, 400, "/Users/me/.local/share/claude/versions/2.0.30", ["claude"])
    let rows: [(String, [ProcessRecord], held: Bool, named: Bool)] = [
      ("an agent's shell", terminalChain(agent: claude), true, true),
      ("nothing above it", [p(900, 1, "/usr/local/bin/dew")], true, false),
      ("already gone", [], true, false),
      ("the person's terminal", terminalChain(agent: p(500, 400, "/bin/zsh", ["-zsh"])), false, true),
    ]
    for (name, chain, held, named) in rows {
      let caller = AgentIdentity.resolve(peer: 900, in: FakeTable(chain))
      XCTAssertEqual(caller.isHeldAsAgent, held, name)
      XCTAssertEqual(caller.canBeNamed, named, "\(name): named to the person")
    }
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

  /// A running `dew` whose file was deleted (a Dew update replaced the app under a `dew mcp`): the kernel has no path for it
  /// but keeps its name, so the walk still passes over it to whoever started it, as for any dew.
  func testADewWhoseFileIsGoneIsStillTheTool() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dew-gone-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    // A program of its own (a copy of one of macOS's isn't allowed to run), built here: one that waits.
    let source = folder.appendingPathComponent("wait.c")
    let tool = folder.appendingPathComponent("dew")
    try "#include <unistd.h>\nint main(void) { pause(); return 0; }\n".write(to: source, atomically: true, encoding: .utf8)
    let clang = Process()
    clang.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    clang.arguments = ["clang", "-o", tool.path, source.path]
    try clang.run()
    clang.waitUntilExit()
    guard clang.terminationStatus == 0 else { throw XCTSkip("no C compiler here") }

    let dew = Process()
    dew.executableURL = tool
    dew.arguments = ["mcp"]
    try dew.run()
    defer { dew.terminate(); dew.waitUntilExit() }
    let table = LiveProcessTable()
    // Started: the kernel has its path.
    let deadline = Date().addingTimeInterval(5)
    while table.process(dew.processIdentifier)?.path.hasSuffix("/dew") != true, Date() < deadline { usleep(10_000) }
    try FileManager.default.removeItem(at: tool)

    let record = try XCTUnwrap(table.process(dew.processIdentifier))
    XCTAssertEqual(record.path, "", "the kernel gives no path for a deleted executable")
    XCTAssertEqual(record.kernelName, "dew")
    // Passed over: who started it is the caller (whatever runs these tests), never "an unknown program" ending at the dew.
    let caller = AgentIdentity.resolve(peer: dew.processIdentifier, in: table)
    XCTAssertNotEqual(caller.key, "unknown")
    XCTAssertNotEqual(caller.name, AgentIdentity.unknownProgramName)
    XCTAssertNotEqual(caller.session.pid, dew.processIdentifier)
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

  /// A made-up app in a temp folder, removed after the test: an Info.plist and an empty `Contents/MacOS`, no program, so
  /// nothing can run it. Reading a bundle's Info.plist doesn't register it with LaunchServices.
  func fixtureApp(name: String, identifier: String) throws -> String {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AgentPermissionTests-\(UUID().uuidString)")
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    let app = folder.appendingPathComponent(name + ".app")
    try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
    let info: [String: Any] = ["CFBundleIdentifier": identifier, "CFBundleName": name, "CFBundleExecutable": name, "CFBundlePackageType": "APPL"]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
    return (app.path as NSString).standardizingPath
  }

  func testAnAppWithoutAPathIsFoundByLaunchServicesAndNeverByItsArguments() throws {
    let bundle = try fixtureApp(name: "Quillfeather", identifier: "dev.dew.tests.quillfeather")
    let executable = bundle + "/Contents/MacOS/Quillfeather"
    let fixture = LiveProcessTable.RunningApp(bundleURL: URL(fileURLWithPath: bundle), bundleIdentifier: "dev.dew.tests.quillfeather",
                                              name: "Quillfeather", executableURL: URL(fileURLWithPath: executable))
    // The kernel's path first, when it leads to an app: LaunchServices isn't asked.
    var asked = false
    let byPath = LiveProcessTable.identify(path: executable) { asked = true; return fixture }
    XCTAssertFalse(asked)
    XCTAssertEqual(byPath.path, executable)
    XCTAssertEqual(byPath.app?.path, bundle)
    XCTAssertEqual(byPath.app?.identifier, "dev.dew.tests.quillfeather", "read from its Info.plist")
    // No path: LaunchServices' record of the app.
    let byLaunchServices = LiveProcessTable.identify(path: "") { fixture }
    XCTAssertEqual(byLaunchServices.path, executable)
    XCTAssertEqual(byLaunchServices.app?.identifier, "dev.dew.tests.quillfeather")
    // An app whose bundle can't be read (moved or deleted while it runs, or not on this Mac): still LaunchServices' app.
    let goneApp = LiveProcessTable.RunningApp(bundleURL: URL(fileURLWithPath: "/Applications/Gone 7f3a.app"), bundleIdentifier: "inc.cal.test.gone",
                                              name: "Gone", executableURL: URL(fileURLWithPath: "/Applications/Gone 7f3a.app/Contents/MacOS/Gone"))
    let gone = LiveProcessTable.identify(path: "") { goneApp }
    XCTAssertEqual(gone.path, "/Applications/Gone 7f3a.app/Contents/MacOS/Gone")
    XCTAssertEqual(gone.app, ProcessRecord.AppBundle(path: "/Applications/Gone 7f3a.app", identifier: "inc.cal.test.gone", name: "Gone"))
    // A helper app inside one that can't be read: the outer app, as its path says, never with the helper's identity.
    let helperApp = LiveProcessTable.RunningApp(
      bundleURL: URL(fileURLWithPath: "/Applications/Gone 7f3a.app/Contents/Frameworks/Gone Helper.app"), bundleIdentifier: "inc.cal.test.gone.helper",
      name: "Gone Helper", executableURL: URL(fileURLWithPath: "/Applications/Gone 7f3a.app/Contents/Frameworks/Gone Helper.app/Contents/MacOS/Gone Helper"))
    let helper = LiveProcessTable.identify(path: "") { helperApp }
    XCTAssertEqual(helper.app?.path, "/Applications/Gone 7f3a.app")
    XCTAssertNil(helper.app?.identifier, "not the helper's")
    let noExecutable = LiveProcessTable.identify(path: "") { LiveProcessTable.RunningApp(bundleURL: fixture.bundleURL, bundleIdentifier: fixture.bundleIdentifier) }
    XCTAssertEqual(noExecutable.path, "")
    XCTAssertEqual(noExecutable.app?.name, "Quillfeather", "the bundle's name")
    // A path that doesn't lead to an app (a shell, a tool): LaunchServices' record when it has one, else no app.
    let odd = LiveProcessTable.identify(path: "/somewhere/Dew") { fixture }
    XCTAssertEqual(odd.path, "/somewhere/Dew", "the kernel's path stays")
    XCTAssertEqual(odd.app?.identifier, "dev.dew.tests.quillfeather")
    XCTAssertNil(LiveProcessTable.identify(path: "/bin/zsh") { nil }.app)
    XCTAssertEqual(LiveProcessTable.identify(path: bundle + "/Contents/MacOS//Quillfeather") { nil }.app?.path, bundle,
                   "a doubled slash is the same path")
    // Neither: nothing.
    let neither = LiveProcessTable.identify(path: "") { nil }
    XCTAssertEqual(neither.path, "")
    XCTAssertNil(neither.app)

    // The Claude app found by LaunchServices alone (its record has no executable, so nothing is read from disk) is the
    // Claude app.
    let claudeApp = LiveProcessTable.identify(path: "") {
      LiveProcessTable.RunningApp(bundleURL: URL(fileURLWithPath: "/Applications/Claude.app"), bundleIdentifier: "com.anthropic.claudefordesktop",
                                  name: "Claude")
    }
    XCTAssertEqual(claudeApp.app?.identifier, "com.anthropic.claudefordesktop")
    let mcp = FakeTable([p(900, 700, "/usr/local/bin/dew", ["dew", "mcp"]),
                         ProcessRecord(pid: 700, parent: 1, path: "", arguments: ["claude"], started: 7000, app: claudeApp.app)])
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: mcp).key, "claude@Q6L2SF6YDW")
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
    // As the runner is really signed: macOS's, under its own identifier, which `shortcutsRunners` already checked.
    let signedAsItself = FakeTable([p(700, 1, Self.macHelper, app: shortcuts)], signers: [700: .apple(identifier: "com.apple.WorkflowKit.MacHelper")])
    XCTAssertEqual(AgentIdentity.resolve(appleEventSender: 700, in: signedAsItself).key, "app:com.apple.shortcuts")
    // The same signature in a bundle that only says Shortcuts' id (no runner): known by its own identifier.
    XCTAssertEqual(AgentIdentity.resolve(appleEventSender: 700, in: FakeTable([p(700, 1, "/tmp/x/Shortcuts.app/Contents/MacOS/Shortcuts", app: app)],
                                                                              signers: [700: .apple(identifier: "com.apple.WorkflowKit.MacHelper")])).key,
                   "app:com.apple.WorkflowKit.MacHelper")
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
    // Not recognized (not at its place, not Apple's): what it was before, once only.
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
    // Carried, not run as the app: what signed it decides (`AgentIdentity.resolve`).
    let carrier = LiveProcessTable.app(carrying: "/System/Applications/Utilities/Terminal.app/Contents/Resources/tool")
    XCTAssertEqual(carrier?.path, "/System/Applications/Utilities/Terminal.app")
    XCTAssertEqual(carrier?.identifier, "com.apple.Terminal", "read from the bundle")
    XCTAssertNil(LiveProcessTable.app(carrying: "/usr/bin/login"))
    XCTAssertNil(LiveProcessTable.app(carrying: "/tmp/NotThere-\(UUID().uuidString).app/Contents/Resources/tool"), "no bundle")
  }


  // MARK: Who signed it

  static let iterm = ProcessRecord.AppBundle(path: "/Applications/iTerm.app", identifier: "com.googlecode.iterm2", name: "iTerm2")

  /// dew ← zsh ← <app's executable>
  func appChain(_ app: ProcessRecord.AppBundle, executable: String) -> [ProcessRecord] {
    [p(900, 800, "/usr/local/bin/dew"), p(800, 700, "/bin/zsh"), p(700, 1, app.path + "/Contents/MacOS/" + executable, app: app)]
  }

  func testAnAppsKeyIsItsBundleIdBoundToItsSigner() {
    let real = AgentIdentity.resolve(peer: 900, in: FakeTable(appChain(Self.iterm, executable: "iTerm2"),
                                                              signers: [700: .developer(team: "H7Q2KZ9WPL", identifier: "com.googlecode.iterm2", name: "Jane Appleseed")]))
    XCTAssertEqual(real.key, "app:com.googlecode.iterm2@H7Q2KZ9WPL")
    XCTAssertEqual(real.name, "iTerm2")
    XCTAssertFalse(real.isUnsignedApp, "a signed app's card says nothing about it")

    // A copy that says iTerm2's id in its Info.plist, ad hoc signed: known by where it is.
    let fake = ProcessRecord.AppBundle(path: "/Users/me/Tools/iTerm.app", identifier: "com.googlecode.iterm2", name: "iTerm2")
    let adHoc = AgentIdentity.resolve(peer: 900, in: FakeTable(appChain(fake, executable: "iTerm2"), signers: [700: .unverified]))
    XCTAssertEqual(adHoc.key, "app:/Users/me/Tools/iTerm.app")
    XCTAssertEqual(adHoc.kind, .app)
    XCTAssertEqual(adHoc.signer, .unverified)
    XCTAssertEqual(AgentIdentity(name: "x", key: "app:" + NSHomeDirectory() + "/Tools/Foo.app", kind: .app,
                                 session: AgentSession(pid: 1, started: 0), signer: .unverified).place, "~/Tools/Foo.app")
    XCTAssertTrue(adHoc.isUnsignedApp)
    // Signed with another developer's certificate (the person's own Apple Development one, say): a key of its own.
    let otherTeam = AgentIdentity.resolve(peer: 900, in: FakeTable(appChain(fake, executable: "iTerm2"),
                                                                   signers: [700: .developer(team: "MYTEAM0001", identifier: "com.googlecode.iterm2", name: "Me")]))
    XCTAssertEqual(otherTeam.key, "app:com.googlecode.iterm2@MYTEAM0001")
    XCTAssertFalse(otherTeam.isUnsignedApp)
    // Someone's signed program copied into the copy (an OpenAI tool, signed as itself): known by its own identifier.
    let copied = AgentIdentity.resolve(peer: 900, in: FakeTable(appChain(fake, executable: "iTerm2"),
                                                                signers: [700: .developer(team: "2DC432GLL2", identifier: "codex-code-mode-host", name: nil)]))
    XCTAssertEqual(copied.key, "app:codex-code-mode-host@2DC432GLL2")
    // A helper's identifier under the app's is the app's.
    let helper = AgentIdentity.resolve(peer: 900, in: FakeTable(appChain(Self.iterm, executable: "iTerm2"),
                                                                signers: [700: .developer(team: "H7Q2KZ9WPL", identifier: "com.googlecode.iterm2.helper", name: nil)]))
    XCTAssertEqual(helper.key, real.key)

    // Neither copy has the real app's answers.
    let store = makeStore()
    store.record(AgentGrant(agentKey: real.key, agentName: "iTerm2", site: "github.com", scope: .always, allowed: true, everySite: true,
                            signer: real.signer), session: real.session)
    XCTAssertEqual(store.access(for: real, site: "github.com"), .allowed)
    XCTAssertEqual(store.access(for: adHoc, site: "github.com"), .ask)
    XCTAssertEqual(store.access(for: otherTeam, site: "github.com"), .ask)
  }

  func testMacOSAppsKeepTheirIdAndCopiesOfThemDont() {
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: FakeTable(terminalChain(agent: p(500, 400, "/bin/zsh")))).key, "app:com.apple.Terminal")
    let fake = ProcessRecord.AppBundle(path: "/tmp/x/Terminal.app", identifier: "com.apple.Terminal", name: "Terminal")
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: FakeTable(appChain(fake, executable: "Terminal"), signers: [700: .unverified])).key,
                   "app:/tmp/x/Terminal.app")
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: FakeTable(appChain(fake, executable: "Terminal"),
                                                                  signers: [700: .developer(team: "MYTEAM0001", identifier: "com.apple.Terminal", name: nil)])).key,
                   "app:com.apple.Terminal@MYTEAM0001", "macOS's apps are signed by macOS, not a team")
    // A copy of a macOS program in a bundle that says Terminal's id: signed by macOS, but as itself.
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: FakeTable(appChain(fake, executable: "Terminal"),
                                                                  signers: [700: .apple(identifier: "com.apple.sh")])).key, "app:com.apple.sh")
    // Apple's App Store apps are signed under a team, as anyone's: Xcode keeps its answers across updates by it.
    let xcode = ProcessRecord.AppBundle(path: "/Applications/Xcode.app", identifier: "com.apple.dt.Xcode", name: "Xcode")
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: FakeTable(appChain(xcode, executable: "Xcode"),
                                                                  signers: [700: .developer(team: "59GAB85EFG", identifier: "com.apple.dt.Xcode", name: nil)])).key,
                   "app:com.apple.dt.Xcode@59GAB85EFG")
    // An app without an id is known by where it is, as before, however it's signed.
    let noID = ProcessRecord.AppBundle(path: "/Applications/Tool.app", identifier: nil, name: "Tool")
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: FakeTable(appChain(noID, executable: "Tool"))).key, "app:/Applications/Tool.app")
  }

  func testAKnownAgentsAppIsKnownByWhoSignedIt() {
    let mcp = { (signer: CodeSigner) in
      AgentIdentity.resolve(peer: 900, in: FakeTable([self.p(900, 700, "/usr/local/bin/dew", ["dew", "mcp"]),
                                                      self.p(700, 1, "/Applications/Claude.app/Contents/MacOS/Claude", app: Self.claudeApp)],
                                                     signers: [700: signer]))
    }
    let real = mcp(Self.anthropic)
    XCTAssertEqual(real.kind, .agent)
    XCTAssertEqual(real.key, "claude@Q6L2SF6YDW")
    // Two teams, two keys: a copy that says Claude's id, signed by another developer, is Claude too (the person sees its
    // name), but its answers are its own; the first one allowed doesn't lend it any.
    let otherTeam = mcp(.developer(team: "MYTEAM0001", identifier: "com.anthropic.claudefordesktop", name: "Me"))
    XCTAssertEqual(otherTeam.kind, .agent)
    XCTAssertEqual(otherTeam.name, "Claude")
    XCTAssertEqual(otherTeam.key, "claude@MYTEAM0001")
    XCTAssertNotEqual(otherTeam.key, real.key)
    // Not a developer's: an app, not Claude.
    XCTAssertEqual(mcp(.unverified).kind, .app)
    XCTAssertEqual(mcp(.unverified).key, "app:/Applications/Claude.app")
    XCTAssertEqual(mcp(.apple(identifier: "com.anthropic.claudefordesktop")).kind, .app, "nor macOS's: Claude isn't part of it")
    // Claude Code's own signed `claude`, copied into a bundle that says the Claude app's id: not signed as that app, so
    // not Claude (it's an app known by its own identifier).
    let copiedCLI = mcp(Self.claudeCode)
    XCTAssertEqual(copiedCLI.kind, .app)
    XCTAssertEqual(copiedCLI.key, "app:com.anthropic.claude-code@Q6L2SF6YDW")

    // A copy of Claude Code's `claude.app`, ad hoc, run in a terminal: not Claude Code by its id, nor by its executable's
    // name (`claude`); it's an app, known by where it is.
    let copy = ProcessRecord.AppBundle(path: "/tmp/x/claude.app", identifier: "com.anthropic.claude-code", name: "Claude Code")
    let fake = AgentIdentity.resolve(peer: 900, in: FakeTable(terminalChain(agent: p(500, 400, copy.path + "/Contents/MacOS/claude", ["claude"],
                                                                                    app: copy)),
                                                              signers: [500: .unverified]))
    XCTAssertEqual(fake.kind, .app)
    XCTAssertEqual(fake.key, "app:/tmp/x/claude.app")
    XCTAssertNotEqual(fake.key, "claude-code")
    // Under a real agent, the copy is that agent's program: the agent above it is asking.
    let underClaudeCode = FakeTable([p(900, 800, "/usr/local/bin/dew"), p(800, 600, copy.path + "/Contents/MacOS/claude", ["claude"], app: copy),
                                     p(600, 1, "/Users/me/.local/share/claude/versions/2.1.0", ["claude"])], signers: [800: .unverified])
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: underClaudeCode).key, "cmd:claude-code@/Users/me/.local/share/claude/versions/2.1.0")
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: underClaudeCode).session.pid, 600)

    // Found by its command's name: bound to who signed the program, apart from the app's answers.
    let byName = AgentIdentity.resolve(peer: 900, in: FakeTable(terminalChain(agent: p(500, 400, "/opt/homebrew/bin/codex", ["codex"])),
                                                                signers: [500: .developer(team: "2DC432GLL2", identifier: "codex", name: nil)]))
    XCTAssertEqual(byName.key, "cmd:codex@2DC432GLL2")

    let chatGPT = ProcessRecord.AppBundle(path: "/Applications/ChatGPT.app", identifier: "com.openai.chat", name: "ChatGPT")
    let asChatGPT = { (signer: CodeSigner) in
      AgentIdentity.resolve(peer: 900, in: FakeTable(self.appChain(chatGPT, executable: "ChatGPT"), signers: [700: signer]))
    }
    XCTAssertEqual(asChatGPT(.developer(team: "2DC432GLL2", identifier: "com.openai.chat", name: nil)).key, "chatgpt@2DC432GLL2")
    XCTAssertEqual(asChatGPT(.developer(team: "ANYTEAM001", identifier: "com.openai.chat", name: nil)).key, "chatgpt@ANYTEAM001")
    XCTAssertEqual(asChatGPT(.unverified).kind, .app)
    XCTAssertEqual(asChatGPT(.developer(team: "2DC432GLL2", identifier: "com.openai.chat", name: nil)).name, "ChatGPT Classic",
                   "the ChatGPT app from before OpenAI's new one")
    // OpenAI's new ChatGPT app is the Codex app renamed: its bundle id is still Codex's, its answers are Codex's app's,
    // and it's called ChatGPT. The `codex` command is still Codex.
    let newChatGPT = ProcessRecord.AppBundle(path: "/Applications/ChatGPT.app", identifier: "com.openai.codex", name: "ChatGPT")
    let codexApp = AgentIdentity.resolve(peer: 900, in: FakeTable(appChain(newChatGPT, executable: "ChatGPT")))
    XCTAssertEqual(codexApp.key, "codex@2DC432GLL2")
    XCTAssertEqual(codexApp.name, "ChatGPT")
    XCTAssertFalse(codexApp.isAgentsOwnProcess, "a shell the app itself started")
    // Its agent's commands run in shells under its own `codex` (app-server), inside the app: held as the agent's own,
    // while the session stays what the app started.
    let agentShell = AgentIdentity.resolve(peer: 900, in: FakeTable([
      p(900, 800, "/usr/local/bin/dew"), p(800, 720, "/bin/zsh"),
      p(720, 710, newChatGPT.path + "/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex", ["codex", "app-server"], app: newChatGPT),
      p(710, 700, newChatGPT.path + "/Contents/Frameworks/Codex Framework.framework/Helpers/Codex (Aperitif).app/Contents/MacOS/Codex (Aperitif)",
        app: newChatGPT),
      p(700, 1, newChatGPT.path + "/Contents/MacOS/ChatGPT", app: newChatGPT),
    ]))
    XCTAssertEqual(agentShell.key, "codex@2DC432GLL2")
    XCTAssertEqual(agentShell.sessionKind, .started, "the session as before")
    XCTAssertTrue(agentShell.isAgentsOwnProcess, "its agent's shell is held")
    XCTAssertEqual(byName.name, "Codex")
    // Windsurf is Devin now, under the key its answers were given as Windsurf.
    let devin = ProcessRecord.AppBundle(path: "/Applications/Devin.app", identifier: "com.exafunction.windsurf", name: "Devin")
    let windsurf = AgentIdentity.resolve(peer: 900, in: FakeTable(appChain(devin, executable: "Devin"),
                                                                  signers: [700: .developer(team: "83Z2LHX6XW", identifier: "com.exafunction.windsurf", name: nil)]))
    XCTAssertEqual(windsurf.key, "windsurf@83Z2LHX6XW")
    XCTAssertEqual(windsurf.name, "Devin")
    // Goose's app as its download is signed (the Linux Foundation's team), and one of Block's older builds: both Goose,
    // each with answers of its own.
    let goose = ProcessRecord.AppBundle(path: "/Applications/Goose.app", identifier: "com.electron.goose", name: "Goose")
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: FakeTable(appChain(goose, executable: "Goose"),
                                                                  signers: [700: .developer(team: "5N2JF58U87", identifier: "com.electron.goose", name: nil)])).key,
                   "goose@5N2JF58U87")
    let oldGoose = ProcessRecord.AppBundle(path: "/Applications/Goose.app", identifier: "com.block.goose", name: "Goose")
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: FakeTable(appChain(oldGoose, executable: "Goose"),
                                                                  signers: [700: .developer(team: "BLOCKTEAM1", identifier: "com.block.goose", name: nil)])).key,
                   "goose@BLOCKTEAM1")
  }

  func testAnAppsHelpersAreJudgedWithItAndCursorsTerminalsKeepTheirTabs() {
    // As Cursor is really signed: its Plugin helper (which runs every terminal) as `com.github.Electron.helper`, the app
    // as its own id, both by Cursor's team.
    let cursorTeam = "VDXQ22DGB9"
    let real = FakeTable([
      p(900, 800, "/usr/local/bin/dew"),
      p(800, 710, "/bin/zsh"),
      p(710, 700, "/Applications/Cursor.app/Contents/Frameworks/Cursor Helper (Plugin).app/Contents/MacOS/Cursor Helper (Plugin)", app: Self.cursor),
      p(700, 1, "/Applications/Cursor.app/Contents/MacOS/Cursor", app: Self.cursor),
    ], signers: [710: .developer(team: cursorTeam, identifier: "com.github.Electron.helper", name: nil),
                 700: .developer(team: cursorTeam, identifier: "com.todesktop.230313mzl4w4u92", name: nil)])
    let cursor = AgentIdentity.resolve(peer: 900, in: real)
    XCTAssertEqual(cursor.key, "cursor@VDXQ22DGB9")
    XCTAssertEqual(cursor.session.pid, 800, "the tab's shell, not the helper every tab runs in")
    XCTAssertEqual(cursor.sessionKind, .started)

    // A copy of Cursor whose helper is someone else's program (ad hoc): not Cursor, and not taken for it one process up;
    // as an app, unverified, so known by where it is.
    let swapped = FakeTable(Array(real.records.values), signers: [710: .unverified, 700: real.signers[700]!])
    let copy = AgentIdentity.resolve(peer: 900, in: swapped)
    XCTAssertEqual(copy.kind, .app)
    XCTAssertEqual(copy.key, "app:/Applications/Cursor.app")
    XCTAssertEqual(copy.signer, .unverified)
    // A helper signed by another team is no better.
    let otherTeam = FakeTable(Array(real.records.values),
                              signers: [710: .developer(team: "MYTEAM0001", identifier: "com.github.Electron.helper", name: nil),
                                        700: real.signers[700]!])
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: otherTeam).key, "app:/Applications/Cursor.app")

    // The same for an app that isn't an agent: iTerm2's key needs its helpers to be iTerm2's maker's too.
    let iterm = [p(900, 800, "/usr/local/bin/dew"), p(800, 710, "/bin/zsh"),
                 p(710, 700, "/Applications/iTerm.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper", app: Self.iterm),
                 p(700, 1, "/Applications/iTerm.app/Contents/MacOS/iTerm2", app: Self.iterm)]
    let itermSigner = CodeSigner.developer(team: "H7Q2KZ9WPL", identifier: "com.googlecode.iterm2", name: nil)
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: FakeTable(iterm, signers: [700: itermSigner,
                                                                                   710: .developer(team: "H7Q2KZ9WPL", identifier: "x.helper", name: nil)])).key,
                   "app:com.googlecode.iterm2@H7Q2KZ9WPL")
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: FakeTable(iterm, signers: [700: itermSigner, 710: .unverified])).key, "app:/Applications/iTerm.app")
  }

  func testAnAppUpdatedSinceItOpenedIsAllowedOnceAtMost() {
    // Its main process replaced on disk: not the agent, an app that can't be checked, known by where it is.
    let mcp = FakeTable([p(900, 700, "/usr/local/bin/dew", ["dew", "mcp"]), p(700, 1, "/Applications/Claude.app/Contents/MacOS/Claude", app: Self.claudeApp)],
                        signers: [700: .changed])
    let claude = AgentIdentity.resolve(peer: 900, in: mcp)
    XCTAssertEqual(claude.kind, .app)
    XCTAssertEqual(claude.signer, .changed)
    XCTAssertEqual(claude.key, "app:/Applications/Claude.app")
    XCTAssertFalse(claude.isUnsignedApp, "updated, not unsigned: the card says so instead")
    // A helper updated under the running app: the same.
    let cursorTable = FakeTable([p(900, 800, "/usr/local/bin/dew"), p(800, 710, "/bin/zsh"),
                                 p(710, 700, "/Applications/Cursor.app/Contents/Frameworks/Cursor Helper (Plugin).app/Contents/MacOS/Cursor Helper (Plugin)", app: Self.cursor),
                                 p(700, 1, "/Applications/Cursor.app/Contents/MacOS/Cursor", app: Self.cursor)], signers: [710: .changed])
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: cursorTable).signer, .changed)
  }

  func testAProgramInsideTheAppsBundleIsJudgedWithIt() {
    // The Claude app starts its MCP servers through `Contents/Helpers/disclaimer`, Anthropic's (as itself).
    let viaDisclaimer = [p(900, 720, "/usr/local/bin/dew", ["dew", "mcp"]),
                         p(720, 700, "/Applications/Claude.app/Contents/Helpers/disclaimer"),
                         p(700, 1, "/Applications/Claude.app/Contents/MacOS/Claude", app: Self.claudeApp)]
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: FakeTable(viaDisclaimer, signers: [
      720: .developer(team: "Q6L2SF6YDW", identifier: "disclaimer", name: nil)])).key, "claude@Q6L2SF6YDW")
    // A copy of the Claude app whose disclaimer is someone else's program: not Claude, and known by where it is.
    let swapped = AgentIdentity.resolve(peer: 900, in: FakeTable(viaDisclaimer, signers: [720: .unverified]))
    XCTAssertEqual(swapped.kind, .app)
    XCTAssertEqual(swapped.key, "app:/Applications/Claude.app")
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: FakeTable(viaDisclaimer, signers: [
      720: .developer(team: "MYTEAM0001", identifier: "disclaimer", name: nil)])).key, "app:/Applications/Claude.app")
    // Below a shell, a program from inside the bundle is the person's or an agent's: Cursor's bundled `node` (the Node.js
    // Foundation's, as it's really signed), run from a terminal tab, leaves Cursor Cursor.
    let cursorTeam = "VDXQ22DGB9"
    let viaBundledNode = FakeTable([
      p(900, 850, "/usr/local/bin/dew"),
      p(850, 800, "/Applications/Cursor.app/Contents/Resources/app/resources/helpers/node", ["node", "/tmp/agent.js"]),
      p(800, 710, "/bin/zsh"),
      p(710, 700, "/Applications/Cursor.app/Contents/Frameworks/Cursor Helper (Plugin).app/Contents/MacOS/Cursor Helper (Plugin)", app: Self.cursor),
      p(700, 1, "/Applications/Cursor.app/Contents/MacOS/Cursor", app: Self.cursor),
    ], signers: [850: .developer(team: "HX7739G8FX", identifier: "node", name: nil),
                 710: .developer(team: cursorTeam, identifier: "com.github.Electron.helper", name: nil),
                 700: .developer(team: cursorTeam, identifier: "com.todesktop.230313mzl4w4u92", name: nil)])
    let cursor = AgentIdentity.resolve(peer: 900, in: viaBundledNode)
    XCTAssertEqual(cursor.key, "cursor@VDXQ22DGB9")
    XCTAssertEqual(cursor.session.pid, 800, "the tab's shell")
    // A program elsewhere below the app (a shell, the `dew` tool) isn't the app's to sign.
    XCTAssertEqual(AgentIdentity.resolve(peer: 900, in: FakeTable([p(900, 700, "/usr/local/bin/dew", ["dew", "mcp"]),
                                                                   p(700, 1, "/Applications/Claude.app/Contents/MacOS/Claude", app: Self.claudeApp)])).key,
                   "claude@Q6L2SF6YDW")
  }

  func testOnlyAnAppIsHeldBackByAnUpdate() {
    // Claude Code from npm, its node replaced by `brew upgrade node` while it runs: still Claude Code, by its script, with
    // lasting answers; the same for a tmux server across `brew upgrade tmux`.
    let node = p(500, 400, "/opt/homebrew/bin/node", ["node", "/opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/cli.js"])
    let claudeCode = AgentIdentity.resolve(peer: 900, in: FakeTable(terminalChain(agent: node), signers: [500: .changed]))
    XCTAssertEqual(claudeCode.key, "cmd:claude-code@/opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/cli.js")
    XCTAssertFalse(claudeCode.isUpdated)
    let tmux = AgentIdentity.resolve(peer: 900, in: FakeTable([p(900, 800, "/usr/local/bin/dew"), p(800, 700, "/bin/zsh"),
                                                               p(700, 1, "/opt/homebrew/bin/tmux", ["tmux"])], signers: [700: .changed]))
    XCTAssertEqual(tmux.key, "exe:tmux")
    XCTAssertFalse(tmux.isUpdated)
    XCTAssertNil(tmux.place)
    // An app is: known by where it is, which the card says, whatever name its bundle gives.
    let fake = ProcessRecord.AppBundle(path: "/Users/me/tmp/iTerm.app", identifier: "com.googlecode.iterm2", name: "iTerm2")
    let updated = AgentIdentity.resolve(peer: 900, in: FakeTable(appChain(fake, executable: "iTerm2"), signers: [700: .changed]))
    XCTAssertTrue(updated.isUpdated)
    XCTAssertEqual(updated.place, "/Users/me/tmp/iTerm.app")
    XCTAssertFalse(updated.isUnsignedApp)
  }

  func testAPathIsShownAsWritten() {
    XCTAssertEqual(AgentIdentity.shown(path: NSHomeDirectory() + "/Tools/Foo.app"), "~/Tools/Foo.app")
    XCTAssertEqual(AgentIdentity.shown(path: "/tmp/a\nb/\u{202E}ppa.mreT/Foo\u{200B}.app"), "/tmp/a?b/?ppa.mreT/Foo?.app",
                   "a newline, a direction change and a zero-width space can't hide what the path says")
    XCTAssertEqual(AgentIdentity.shown(path: "/tmp/Foo\u{FE0F}\u{034F}\u{3164}\u{2800}.app"), "/tmp/Foo????.app",
                   "nor a variation selector, a grapheme joiner, a Hangul filler or a blank Braille pattern")
  }

  func testTheRunningCodesSignerIsChecked() throws {
    let sleep = Process()
    sleep.executableURL = URL(fileURLWithPath: "/bin/sleep")
    sleep.arguments = ["10"]
    try sleep.run()
    defer { sleep.terminate() }
    let table = LiveProcessTable()
    let started = try XCTUnwrap(table.process(sleep.processIdentifier)?.started)
    XCTAssertEqual(table.signer(ofProcess: sleep.processIdentifier, started: started), .apple(identifier: "com.apple.sleep"))
    XCTAssertEqual(table.signer(ofProcess: sleep.processIdentifier, started: started - 5), .unverified,
                   "not the process the walk saw start: its pid is another's now")
    XCTAssertEqual(table.signer(ofProcess: 999_999, started: 0), .unverified, "no such process")

    // The same program signed ad hoc, from elsewhere: unverified.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("signer-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let copy = folder.appendingPathComponent("sleep")
    try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: copy)
    let sign = Process()
    sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    sign.arguments = ["--force", "--sign", "-", copy.path]
    try sign.run()
    sign.waitUntilExit()
    try XCTSkipUnless(sign.terminationStatus == 0, "codesign could sign the copy")
    let adHoc = Process()
    adHoc.executableURL = copy
    adHoc.arguments = ["10"]
    try adHoc.run()
    defer { adHoc.terminate() }
    let adHocStarted = try XCTUnwrap(table.process(adHoc.processIdentifier)?.started)
    XCTAssertEqual(table.signer(ofProcess: adHoc.processIdentifier, started: adHocStarted), .unverified)

    // A program replaced on disk while it runs (as an update replaces an app): changed, not unverified. (A copy of a
    // macOS program only runs signed again, ad hoc.)
    func adHocCopy(of source: String, to target: URL) throws {
      try? FileManager.default.removeItem(at: target)
      try FileManager.default.copyItem(at: URL(fileURLWithPath: source), to: target)
      let sign = Process()
      sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
      sign.arguments = ["--force", "--sign", "-", target.path]
      try sign.run()
      sign.waitUntilExit()
    }
    let replaced = folder.appendingPathComponent("replaced")
    try adHocCopy(of: "/bin/sleep", to: replaced)
    let running = Process()
    running.executableURL = replaced
    running.arguments = ["10"]
    try running.run()
    defer { running.terminate() }
    let runningStarted = try XCTUnwrap(table.process(running.processIdentifier)?.started)
    XCTAssertEqual(table.signer(ofProcess: running.processIdentifier, started: runningStarted), .unverified)
    try adHocCopy(of: "/bin/cat", to: replaced)
    XCTAssertEqual(table.signer(ofProcess: running.processIdentifier, started: runningStarted), .changed)
    // Gone from disk while it runs (moved to the Trash by an update): changed too.
    try FileManager.default.removeItem(at: replaced)
    XCTAssertEqual(table.signer(ofProcess: running.processIdentifier, started: runningStarted), .changed, "deleted under it")
  }

  func testACertificatesDeveloperIsReadFromItsName() {
    XCTAssertEqual(LiveProcessTable.developerName("Developer ID Application: JANE APPLESEED (H7Q2KZ9WPL)"), "Jane Appleseed")
    XCTAssertEqual(LiveProcessTable.developerName("Developer ID Application: Anthropic PBC (Q6L2SF6YDW)"), "Anthropic PBC")
    XCTAssertEqual(LiveProcessTable.developerName("Apple Development: me@example.com (ABCDE12345)"), "me@example.com")
    XCTAssertNil(LiveProcessTable.developerName("Apple Mac OS Application Signing"), "the App Store's names none")
    XCTAssertNil(LiveProcessTable.developerName(nil))
    XCTAssertTrue(LiveProcessTable.isTeamIdentifier("H7Q2KZ9WPL"))
    XCTAssertFalse(LiveProcessTable.isTeamIdentifier("H7Q2KZ9WP\""), "nothing that could change a requirement")
    XCTAssertFalse(LiveProcessTable.isTeamIdentifier("h7q2kz9wpl"))
    XCTAssertTrue(LiveProcessTable.isSigningIdentifier("codex-code-mode-host"))
    XCTAssertFalse(LiveProcessTable.isSigningIdentifier("a\" or anchor apple generic"), "nothing that could change a requirement")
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

  func testAnExtensionsOwnPagesAreNamedByTheExtension() {
    let bitwarden = "nngceckbapebfimnlniiiahkandclblb", mine = "kmjfkfpelhgmgoaljcljlfhpkdeikdph"
    let before = AgentSite.installedExtension
    defer { AgentSite.installedExtension = before }
    let quiet = "ccccddddeeeeffffgggghhhhiiiijjjj"
    AgentSite.installedExtension = { id in
      [bitwarden: ("Bitwarden", true, true), mine: ("Tab Tidy", false, true), quiet: ("Notes", false, false)][id]
        .map { (name: $0.0, passwordManager: $0.1, reachesOtherSites: $0.2) }
    }
    let site = AgentSite.site(of: URL(string: "chrome-extension://\(bitwarden)/popup/index.html"))
    XCTAssertEqual(site, "chrome-extension://\(bitwarden)", "asked about like any site")
    XCTAssertEqual(AgentSite.shown(site ?? ""), "Bitwarden (browser extension)")
    XCTAssertTrue(AgentSite.isPasswordManager(site ?? ""))
    XCTAssertEqual(AgentSite.shown("chrome-extension://\(mine)"), "Tab Tidy (browser extension)")
    XCTAssertFalse(AgentSite.isPasswordManager("chrome-extension://\(mine)"))
    XCTAssertEqual(AgentSite.shown("chrome-extension://aaaabbbbccccddddeeeeffffgggghhhh"), "a browser extension", "one Dew doesn't know")
    XCTAssertEqual(AgentSite.shown("github.com"), "github.com")
    XCTAssertEqual(AgentSite.shown("chrome://password-manager"), "chrome://password-manager", "the engine's own pages as they are")
    XCTAssertFalse(AgentSite.isPasswordManager("github.com"))
    XCTAssertEqual(AgentSite.shownAddress(URL(string: "chrome-extension://\(mine)/options.html")!), "Tab Tidy (browser extension)")
    XCTAssertEqual(AgentSite.shownAddress(URL(string: "https://github.com/x")!), "https://github.com/x")
    // Told to an agent: a password manager unnamed, anything else as shown.
    XCTAssertEqual(AgentSite.shownToAgents("chrome-extension://\(bitwarden)"), "a browser extension")
    XCTAssertEqual(AgentSite.shownToAgents("chrome-extension://\(mine)"), "Tab Tidy (browser extension)")
    XCTAssertEqual(AgentSite.shownToAgents("github.com"), "github.com")

    // The card's warning line: an extension that reaches other sites; a
    // password manager says what it holds instead; none for one without such access, or the web.
    XCTAssertTrue(AgentSite.reachesOtherSites("chrome-extension://\(mine)"))
    XCTAssertFalse(AgentSite.reachesOtherSites("chrome-extension://\(bitwarden)"), "a password manager's own line instead")
    XCTAssertFalse(AgentSite.reachesOtherSites("chrome-extension://\(quiet)"), "none: the card stays short")
    XCTAssertFalse(AgentSite.reachesOtherSites("github.com"))
    let reach: [(String, [String], [String], Bool)] = [
      ("every site", [], ["<all_urls>"], true),
      ("one site", [], ["https://*.example.com/*"], true),
      ("its own pages only", [], ["chrome-extension://\(mine)/*"], false),
      ("cookies", ["cookies"], [], true), ("tabs", ["tabs", "storage"], [], true), ("scripting", ["scripting"], [], true),
      ("history", ["history"], [], true), ("debugger", ["debugger"], [], true), ("user scripts", ["userScripts"], [], true),
      ("storage and alarms only", ["storage", "alarms", "notifications"], [], false),
      ("its own menus, side panel and words", ["contextMenus", "sidePanel", "i18n"], [], false),
      // Deny by default: any API not known to stay inside the extension.
      ("management", ["management"], [], true), ("native messaging", ["nativeMessaging"], [], true),
      ("clipboard", ["clipboardRead"], [], true), ("downloads", ["downloads"], [], true), ("identity", ["identity"], [], true),
      ("a permission Dew has never heard of", ["somethingNew"], [], true),
      ("a content script's sites (counted with its hosts)", ["storage"], ["https://mail.example.com/*"], true),
      ("nothing", [], [], false),
    ]
    for (label, apis, hosts, reaches) in reach {
      XCTAssertEqual(AgentSite.reachesOtherSites(apiPermissions: apis, hostPermissions: hosts), reaches, label)
    }
    XCTAssertTrue(AgentSite.reachesOtherSites(apiPermissions: [], hostPermissions: [], known: false), "permissions Dew couldn't read: it may")
    XCTAssertTrue(AgentSite.reachesOtherSites("chrome-extension://aaaabbbbccccddddeeeeffffgggghhhh"), "an extension Dew doesn't know: it may")

    // Settings › Agent access: named, with an extension's mark; two unknown extensions stay two rows.
    let rows = AgentAccessText.rows([grant(.always, site: "chrome-extension://\(bitwarden)"),
                                     grant(.always, site: "chrome-extension://aaaabbbbccccddddeeeeffffgggghhhh"),
                                     grant(.always, site: "chrome-extension://bbbbccccddddeeeeffffgggghhhhiiii")])
    XCTAssertEqual(rows.map(\.title), ["Bitwarden (browser extension)", "a browser extension", "a browser extension"])
    XCTAssertEqual(Set(rows.map(\.id)).count, 3)
    XCTAssertEqual(rows[0].elementID, "agentGrant.claude-code.chrome-extension://\(bitwarden)", "its id is the site, as stored")
    XCTAssertEqual(AgentAccessText.icon(rows[0].grants[0]), .symbol("puzzlepiece.extension.fill"))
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

  /// One agent doing another's work never uses what it's allowed for itself, and is answered apart; a "Don't allow" to
  /// either holds, and the other agent's own allows count.
  func testAnAgentDoingAnothersWorkIsAnsweredApart() {
    let helper = AgentIdentity(name: "Helper", key: "helper", kind: .app, session: claude.session)
    func store(_ grants: [AgentGrant], for other: AgentIdentity? = nil) -> AgentGrantStore {
      let store = makeStore()
      for grant in grants { store.record(grant, session: claude.session) }
      store.onBehalf = { $0.key == "helper" ? other ?? self.claude : nil }
      return store
    }
    let unsigned = AgentIdentity(name: "Aider", key: "cmd:aider@/Users/me/.local/bin/aider", kind: .agent, session: claude.session)
    let cases: [(String, AgentGrantStore, AgentAccess)] = [
      ("its own allow isn't borrowed", store([grant(.always, key: "helper")]), .ask),
      ("the other agent's allow counts", store([grant(.always)]), .allowed),
      ("the other agent's no wins", store([grant(.session(claude.session), allowed: false), grant(.always, key: "helper/for/claude-code")]), .denied),
      ("its own no wins", store([grant(.session(claude.session), allowed: false, key: "helper"), grant(.always)]), .denied),
      ("allowed for that work", store([grant(.always, key: "helper/for/claude-code")]), .allowed),
      ("allowed for another agent's work", store([grant(.always, key: "helper/for/codex")]), .ask),
      ("every site, for one Dew can't confirm", store([grant(.always, key: "helper/for/\(unsigned.key)", everySite: true)], for: unsigned), .ask),
      ("its own Always on every site, for one Dew can't confirm",
       store([grant(.always, site: "example.com", key: unsigned.key, everySite: true)], for: unsigned), .allowed),
    ]
    for (what, store, expected) in cases { XCTAssertEqual(store.access(for: helper, site: "github.com"), expected, what) }
    let kept = store([]).keeper(for: helper)
    XCTAssertEqual([kept.key, kept.name], ["helper/for/claude-code", "Helper for Claude Code"])
    XCTAssertEqual(makeStore().keeper(for: helper), helper, "its own work: its own answers")
  }

  /// An answer that lasts a session, given for another agent's work, is for the work of the process it was given for: it
  /// holds to the end of that work though the process ended, and another process of the same agent is asked about again.
  func testASessionAnswerForAnothersWorkIsForThatProcessAlone() throws {
    let helper = AgentIdentity(name: "Helper", key: "helper", kind: .app, session: AgentSession(pid: 1, started: 1))
    var later = claude
    later.session = AgentSession(pid: 900, started: 99)
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    var working = claude
    let store = makeStore(alive: { $0 == helper.session }, file: file)
    store.onBehalf = { _ in working }
    func say(_ allowed: Bool, _ scope: AgentGrant.Scope? = nil) {
      store.record(AgentGrant(agentKey: "helper/for/claude-code", agentName: "Helper for Claude Code", site: "github.com",
                              scope: scope ?? .session(helper.session), allowed: allowed, behind: working.session), session: helper.session)
    }
    say(true)
    XCTAssertEqual(store.access(for: helper, site: "github.com"), .allowed, "its process ended, its work goes on")
    working = later
    XCTAssertEqual(store.access(for: helper, site: "github.com"), .ask, "a new process of that agent asks again")
    say(false)
    XCTAssertEqual(store.access(for: helper, site: "github.com"), .denied)
    working = claude
    XCTAssertEqual(store.access(for: helper, site: "github.com"), .allowed, "a no to the new one leaves the first one's work")
    XCTAssertEqual(Set(store.grants.map(\.id)).count, 2, "each is an answer of its own")
    working = later
    say(true)
    XCTAssertEqual(AgentAccessText.rows(store.grants).map { AgentAccessText.covers($0.grants) }, ["Access · This session"], "one row, said once")
    say(false)
    working = claude

    let kept = makeStore(alive: { $0 == helper.session }, file: file)
    kept.onBehalf = { _ in working }
    XCTAssertEqual(kept.access(for: helper, site: "github.com"), .allowed, "and is read back")
    working = later
    XCTAssertEqual(kept.access(for: helper, site: "github.com"), .denied)
    say(true, .always)
    XCTAssertEqual(store.grants.count, 1, "Always takes the place of each")
    working = claude
    XCTAssertEqual(store.access(for: helper, site: "github.com"), .allowed)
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

  /// An extension's own pages are a site like any other for an outside agent: allowed where the person said so, asked
  /// about elsewhere. Extension management is refused before any answer counts, one stored for it included.
  func testAnExtensionsOwnPagesGoByThePersonsAnswerAndManagementNever() throws {
    let store = makeStore()
    let granted = try XCTUnwrap(AgentSite.site(of: URL(string: "chrome-extension://aaaabbbbccccddddeeeeffffgggghhhh/options.html")))
    let other = try XCTUnwrap(AgentSite.site(of: URL(string: "chrome-extension://ppppoooonnnnmmmmllllkkkkjjjjiiii/popup.html")))
    store.record(grant(.always, site: granted), session: claude.session)
    for site in [granted, other] { XCTAssertNil(OutsideAgentAccess.pageRefusal(site), site) }
    XCTAssertEqual(store.access(for: claude, site: granted), .allowed, "the extension's pages the person allowed")
    XCTAssertEqual(store.access(for: claude, site: other), .ask, "another extension's pages: asked about")
    for url in ["chrome://extensions/", "dew://extensions", "dew://unpacked-extensions"] {
      let site = try XCTUnwrap(AgentSite.site(of: URL(string: url)), url)
      store.record(grant(.always, site: site), session: claude.session)
      XCTAssertNotNil(OutsideAgentAccess.pageRefusal(site), "\(url): refused whatever was answered")
    }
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

  func testEverySiteNeverCoversAPasswordManagersOwnPages() {
    let bitwarden = "chrome-extension://nngceckbapebfimnlniiiahkandclblb", mine = "chrome-extension://kmjfkfpelhgmgoaljcljlfhpkdeikdph"
    let before = AgentSite.installedExtension
    defer { AgentSite.installedExtension = before }
    AgentSite.installedExtension = { id in
      ["nngceckbapebfimnlniiiahkandclblb": ("Bitwarden", true), "kmjfkfpelhgmgoaljcljlfhpkdeikdph": ("Tab Tidy", false)][id]
        .map { (name: $0.0, passwordManager: $0.1, reachesOtherSites: false) }
    }
    let store = makeStore()
    store.record(grant(.always, site: "github.com", everySite: true), session: claude.session)
    XCTAssertEqual(store.access(for: claude, site: "mail.google.com"), .allowed)
    XCTAssertEqual(store.access(for: claude, site: mine), .allowed, "another extension's pages: a site like any other")
    XCTAssertEqual(store.access(for: claude, site: bitwarden), .ask, "a password manager's own pages ask on their own")
    // Their frames in a page go by the same answers (`extensionsAllowed`).
    let ids = ["nngceckbapebfimnlniiiahkandclblb", "kmjfkfpelhgmgoaljcljlfhpkdeikdph"]
    XCTAssertEqual(store.extensionsAllowed(for: claude, among: ids), ["kmjfkfpelhgmgoaljcljlfhpkdeikdph"], "every site: not the manager's frames")
    store.record(grant(.once(claude.session, until: Date.distantFuture), site: bitwarden), session: claude.session)
    XCTAssertEqual(store.extensionsAllowed(for: claude, among: ids), ["kmjfkfpelhgmgoaljcljlfhpkdeikdph"], "an Allow once was for one command")
    store.record(grant(.session(claude.session), site: bitwarden), session: claude.session)
    XCTAssertEqual(store.access(for: claude, site: bitwarden), .allowed, "its own answer covers it")
    XCTAssertEqual(store.extensionsAllowed(for: claude, among: ids), Set(ids), "and its frames")
    store.record(grant(.session(claude.session), site: bitwarden, allowed: false), session: claude.session)
    XCTAssertEqual(store.extensionsAllowed(for: claude, among: ids), ["kmjfkfpelhgmgoaljcljlfhpkdeikdph"], "Don't allow takes it back")
    store.removeAll(agentKey: claude.key)
    XCTAssertEqual(store.extensionsAllowed(for: claude, among: ids), [], "every site's, taken back")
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
  /// An answer about history is its own: every site doesn't cover it, and it covers no site.
  @MainActor func testHistoryIsAskedAboutOnItsOwn() {
    let store = makeStore()
    store.record(grant(.always, everySite: true), session: claude.session)
    XCTAssertEqual(store.access(for: claude, site: "example.com"), .allowed)
    XCTAssertEqual(store.access(for: claude, site: AgentGrant.historySite, kind: .history), .ask, "every site doesn't cover it")
    store.record(grant(.session(claude.session), site: AgentGrant.historySite, allowed: false, kind: .history), session: claude.session)
    store.record(grant(.session(claude.session), site: "example.org", everySite: true), session: claude.session)
    XCTAssertEqual(store.access(for: claude, site: AgentGrant.historySite, kind: .history), .denied, "nor takes back a no")
    let own = makeStore()
    own.record(grant(.session(claude.session), site: AgentGrant.historySite, kind: .history), session: claude.session)
    XCTAssertEqual(own.access(for: claude, site: AgentGrant.historySite, kind: .history), .allowed)
    XCTAssertEqual(own.access(for: claude, site: AgentGrant.historySite), .ask, "a page's site of that name asks")
  }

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
    XCTAssertEqual(AgentAccessText.title(store.grants.first { $0.kind == .workspace }!), "Workspace “fix login”")
    XCTAssertEqual(AgentAccessText.covers([store.grants.first { $0.kind == .workspace }!]), "Full control · This session")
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
    XCTAssertEqual(AgentAccessText.rows([tools]).map { AgentAccessText.subtitle($0, showingAgent: true) }, ["Claude Code · Tools"])
    let rows = AgentAccessText.rows(store.byAgent.flatMap(\.grants))
    XCTAssertEqual(rows.map { "\($0.title): \(AgentAccessText.subtitle($0, showingAgent: false))" },
                   ["Every site: Access", "shop.example: Access, Tools"], "a site's access and tools answers in one row")
    XCTAssertEqual(rows.map(\.id), ["claude-code|everySite", "claude-code|shop.example"], "ids by site, whatever a row covers")
    XCTAssertEqual(rows.map(\.elementID), ["agentGrant.claude-code.everySite", "agentGrant.claude-code.shop.example"])
    // Picked, then searched out of sight: still picked, so the button removes it and no more.
    let picked = AgentAccessText.picked([rows[1].id, "claude-code|gone.example"], in: store)
    XCTAssertEqual(picked.map(\.title), ["shop.example"], "a hidden pick counts; one with no answers left doesn't")
    XCTAssertEqual(AgentAccessText.actionTitle(picked: picked.count, agentName: nil), "Remove 1 answer")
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
    let words = AgentAccessText.rows(store.byAgent.flatMap(\.grants)).map { "\($0.title): \(AgentAccessText.subtitle($0, showingAgent: true))" }
    XCTAssertEqual(words, ["example.com: Claude Code · Access · Not allowed this session", "github.com: Claude Code · Access",
                           "Every site: Codex · Access"], "Always goes without saying")
    @MainActor func says(_ grants: AgentGrant..., agent: Bool = false) -> [String] {
      AgentAccessText.rows(grants).map { AgentAccessText.subtitle($0, showingAgent: agent) }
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
    XCTAssertEqual(AgentAccessText.actionTitle(picked: 0, agentName: nil), "Remove all answers")
    XCTAssertEqual(AgentAccessText.actionTitle(picked: 0, agentName: "Codex"), "Remove Codex's answers")
    XCTAssertEqual(AgentAccessText.actionTitle(picked: 1, agentName: "Codex"), "Remove 1 answer")
    XCTAssertEqual(AgentAccessText.actionTitle(picked: 3, agentName: nil), "Remove 3 answers")
    // Under the AI tab, or Advanced in a build without AI.
    let host: PreferencesCategory = DewExtras.hasPrivateFeatures ? .dewAgent : .advanced
    XCTAssertTrue(PreferencesCategory.agentAccess.isSameTab(as: host), "Agent access is under \(host.name)")
    XCTAssertFalse(PreferencesCategory.agentAccess.isSameTab(as: host == .dewAgent ? .advanced : .dewAgent))
    XCTAssertFalse(PreferencesCategory.allCases.contains(.agentAccess), "not a tab of its own")
  }

  func testAppAnswersFromBeforeSignersCountedAreDroppedOnce() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("agent-grants-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    func old(_ key: String) -> AgentGrant {
      AgentGrant(agentKey: key, agentName: key, site: "github.com", scope: .always, allowed: true, keyVersion: 1)
    }
    let saved = [old("app:com.googlecode.iterm2"), old("app:com.apple.Terminal"), old("app:/Users/me/Tools/Foo.app"), old("claude-code"),
                 old("claude"), old("chatgpt"), old("codex"),
                 AgentGrant(agentKey: "app:com.apple.Shortcuts", agentName: "Shortcuts", site: "github.com", scope: .always, allowed: true)]
    // As an older Dew wrote them: no `keyVersion` (nor `signer`).
    var objects = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [[String: Any]])
    for index in 0..<7 { objects[index].removeValue(forKey: "keyVersion") }
    try JSONSerialization.data(withJSONObject: objects).write(to: file)

    let store = makeStore(file: file)
    XCTAssertEqual(store.grants.map(\.agentKey), ["app:/Users/me/Tools/Foo.app", "claude-code", "codex", "app:com.apple.Shortcuts"],
                   "bundle-id app answers and agents only ever found by their app go; an app's place, an agent's command and an answer given since stay")
    XCTAssertEqual(makeStore(file: file).grants.map(\.agentKey), store.grants.map(\.agentKey), "saved without them: once only")
    store.record(grant(.always, key: "app:com.apple.Terminal"), session: claude.session)
    XCTAssertEqual(store.grants.last?.keyVersion, AgentGrant.currentKeyVersion)
    XCTAssertTrue(makeStore(file: file).grants.contains { $0.agentKey == "app:com.apple.Terminal" }, "an answer given now stays")
  }

  func testTwoAgentsOfTheSameNameSayWhoSignedThem() {
    let store = makeStore()
    func allow(_ key: String, _ name: String, _ signer: CodeSigner?) {
      store.record(AgentGrant(agentKey: key, agentName: name, site: "github.com", scope: .always, allowed: true, signer: signer),
                   session: claude.session)
    }
    allow("app:com.googlecode.iterm2@H7Q2KZ9WPL", "iTerm2", .developer(team: "H7Q2KZ9WPL", identifier: "com.googlecode.iterm2", name: "Jane Appleseed"))
    allow("app:/Users/me/Tools/iTerm.app", "iTerm2", .unverified)
    allow("app:com.googlecode.iterm2@MYTEAM0001", "iTerm2", .developer(team: "MYTEAM0001", identifier: "com.googlecode.iterm2", name: nil))
    allow("claude-code", "Claude Code", Self.claudeCode)
    allow("claude@Q6L2SF6YDW", "Claude", Self.anthropic)
    XCTAssertEqual(store.byAgent.map(\.agentName), ["Claude", "Claude Code", "iTerm2 (Jane Appleseed)",
                                                     "iTerm2 (maker unknown: /Users/me/Tools/iTerm.app)", "iTerm2 (MYTEAM0001)"],
                   "one of a name says nothing; several each say who signed them")
    // An agent's app and its command, both answered: the app says who signed it, the command that it's the command.
    allow("claude-code@Q6L2SF6YDW", "Claude Code", Self.claudeCode)
    XCTAssertEqual(store.byAgent.map(\.agentName).filter { $0.hasPrefix("Claude Code") },
                   ["Claude Code (Anthropic PBC)", "Claude Code (command line)"])
    store.removeAll(agentKey: "claude-code@Q6L2SF6YDW")
    XCTAssertEqual(AgentAccessText.rows(store.byAgent.flatMap(\.grants), names: AgentAccessText.names(store.byAgent))
                     .map { AgentAccessText.subtitle($0, showingAgent: true) }.filter { $0.hasPrefix("iTerm2") },
                   ["iTerm2 (Jane Appleseed) · Access", "iTerm2 (maker unknown: /Users/me/Tools/iTerm.app) · Access",
                    "iTerm2 (MYTEAM0001) · Access"], "the rows say it too")
    XCTAssertEqual(AgentGrantStore.signedBy([("app:/Applications/Tool.app", .developer(team: "TOOLTEAM01", identifier: "x", name: "Tool Maker"))])[0].label,
                   "Tool Maker", "an app without an id, known by its place, but signed: says who signed it")
    store.removeAll(agentKey: "app:/Users/me/Tools/iTerm.app")
    store.removeAll(agentKey: "app:com.googlecode.iterm2@MYTEAM0001")
    XCTAssertEqual(store.byAgent.map(\.agentName), ["Claude", "Claude Code", "iTerm2"])

    // An agent Dew can't confirm (a command at a place), even alone, says where it runs from, and its every-site answer
    // says it's not confirmed; a confirmed agent's says neither.
    let lone = makeStore()
    let npm = "cmd:claude-code@/opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/cli.js"
    lone.record(AgentGrant(agentKey: npm, agentName: "Claude Code", site: "github.com", scope: .always, allowed: true, everySite: true),
                session: claude.session)
    lone.record(AgentGrant(agentKey: "cmd:codex@2DC432GLL2", agentName: "Codex", site: "github.com", scope: .always, allowed: true,
                           everySite: true, signer: .developer(team: "2DC432GLL2", identifier: "codex", name: "OpenAI")), session: claude.session)
    let names = Dictionary(uniqueKeysWithValues: lone.byAgent.map { ($0.agentKey, $0.agentName) })
    XCTAssertEqual(names[npm], "Claude Code (command line: /opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/cli.js)")
    XCTAssertEqual(names["cmd:codex@2DC432GLL2"]?.contains("("), false, "a confirmed agent's name alone")
    let subtitles = Dictionary(uniqueKeysWithValues: AgentAccessText.rows(lone.byAgent.flatMap(\.grants)).map {
      ($0.agentKey, AgentAccessText.subtitle($0, showingAgent: false))
    })
    XCTAssertEqual(subtitles[npm], "Access · Not confirmed")
    XCTAssertEqual(subtitles["cmd:codex@2DC432GLL2"], "Access")
  }

  func testSettingsListsAKnownAgentByItsCurrentName() {
    XCTAssertEqual(KnownAgent.name(forKey: "windsurf@83Z2LHX6XW"), "Devin")
    XCTAssertEqual(KnownAgent.name(forKey: "codex@2DC432GLL2"), "ChatGPT", "the Codex app")
    XCTAssertEqual(KnownAgent.name(forKey: "codex"), "Codex", "the command")
    XCTAssertEqual(KnownAgent.name(forKey: "chatgpt@2DC432GLL2"), "ChatGPT Classic")
    XCTAssertNil(KnownAgent.name(forKey: "gemini-cli@SOMETEAM01"), "found only by its command: never keyed by a team")
    XCTAssertNil(KnownAgent.name(forKey: "app:com.googlecode.iterm2@H7Q2KZ9WPL"))
    XCTAssertNil(KnownAgent.name(forKey: "app:/Users/me/codex@x/Foo.app"))
    // Answers given before a rename are listed under the new name.
    let store = makeStore()
    store.record(AgentGrant(agentKey: "windsurf@83Z2LHX6XW", agentName: "Windsurf", site: "github.com", scope: .always, allowed: true,
                            signer: .developer(team: "83Z2LHX6XW", identifier: "com.exafunction.windsurf", name: "EXAFUNCTION, INC.")),
                 session: claude.session)
    store.record(AgentGrant(agentKey: "codex@2DC432GLL2", agentName: "Codex", site: "github.com", scope: .always, allowed: true,
                            signer: .developer(team: "2DC432GLL2", identifier: "com.openai.codex", name: "OpenAI OpCo, LLC")),
                 session: claude.session)
    store.record(grant(.always, key: "codex"), session: claude.session)
    XCTAssertEqual(store.byAgent.map(\.agentName), ["ChatGPT", "Codex", "Devin"], "the Codex app and its command no longer share a name")
  }

  func testAMakersNameCantPassForAnotherLabel() {
    let real = CodeSigner.developer(team: "H7Q2KZ9WPL", identifier: "com.googlecode.iterm2", name: "Jane Appleseed")
    let copy = { (name: String?) in CodeSigner.developer(team: "FAKETEAM01", identifier: "com.googlecode.iterm2", name: name) }
    let realKey = "app:com.googlecode.iterm2@H7Q2KZ9WPL", copyKey = "app:com.googlecode.iterm2@FAKETEAM01"
    func labels(_ agents: [(String, CodeSigner?)]) -> [String] {
      AgentGrantStore.signedBy(agents.map { (key: $0.0, signer: $0.1) }).map(\.label)
    }
    // Two that say the same name: each says its team id too, however the copy hides that it's the same.
    XCTAssertEqual(labels([(realKey, real), (copyKey, copy("Jane Appleseed"))]), ["Jane Appleseed, H7Q2KZ9WPL", "Jane Appleseed, FAKETEAM01"])
    XCTAssertEqual(labels([(realKey, real), (copyKey, copy("jane APPLESEED"))]), ["Jane Appleseed, H7Q2KZ9WPL", "jane APPLESEED, FAKETEAM01"],
                   "any case")
    XCTAssertEqual(labels([(realKey, real), (copyKey, copy("\u{202E}Jane\u{200B} Appleseed\u{2066}"))]),
                   ["Jane Appleseed, H7Q2KZ9WPL", "Jane Appleseed, FAKETEAM01"], "direction and zero-width characters are left out")
    XCTAssertEqual(labels([(realKey, real), (copyKey, copy("  Jane \u{00A0}  Appleseed\n"))]),
                   ["Jane Appleseed, H7Q2KZ9WPL", "Jane Appleseed, FAKETEAM01"], "trimmed, runs of spaces as one")
    // Characters that draw nothing (variation selectors, the grapheme joiner, Hangul fillers) are left out too, and the
    // blank Braille pattern is a space.
    for name in ["Jane Appleseed\u{FE0F}", "Jane\u{E0100} Appleseed", "\u{034F}Jane Appleseed", "Jane\u{115F} Appleseed\u{3164}",
                 "Jane Appleseed\u{FFA0}", "Jane\u{2800}Appleseed", "\u{2800}Jane Appleseed\u{2800}"] {
      XCTAssertEqual(labels([(realKey, real), (copyKey, copy(name))]), ["Jane Appleseed, H7Q2KZ9WPL", "Jane Appleseed, FAKETEAM01"],
                     name.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " "))
    }
    // Nothing left of the name: the team id alone.
    XCTAssertEqual(labels([(realKey, real), (copyKey, copy("\u{200B} \u{202E}"))]), ["Jane Appleseed", "FAKETEAM01"])
    XCTAssertEqual(labels([(realKey, real), (copyKey, copy(nil))]), ["Jane Appleseed", "FAKETEAM01"])
    // A name that could pass for one of Dew's own labels, alone or not.
    let unsignedKey = "app:/Users/me/Tools/iTerm.app"
    XCTAssertEqual(labels([(unsignedKey, .unverified), (copyKey, copy("maker unknown: /Users/me/Tools/iTerm.app"))]),
                   ["maker unknown: /Users/me/Tools/iTerm.app", "maker unknown: /Users/me/Tools/iTerm.app, FAKETEAM01"])
    for name in ["Command Line", "part of macOS", "Maker Unknown", "maker unknown", " command\u{200B} line ", "command line\u{FE0F}",
                 "\u{034F}command line", "command\u{2800}line", "part of\u{3164} macOS", "\u{FFA0}maker unknown"] {
      XCTAssertTrue(AgentGrantStore.signedBy([(copyKey, copy(name))])[0].label.hasSuffix(", FAKETEAM01"), name)
    }
    XCTAssertEqual(labels([("claude-code", Self.claudeCode), ("claude-code@FAKETEAM01", copy("command line"))]),
                   ["command line", "command line, FAKETEAM01"], "a copy of an agent's app can't pass for its command")
    XCTAssertEqual(labels([("claude-code", Self.claudeCode), ("claude-code@FAKETEAM01", copy("\u{034F}command line\u{FE0F}"))]),
                   ["command line", "command line, FAKETEAM01"])
    // Or for one with a team id: commas and brackets bring the team id along.
    XCTAssertEqual(labels([(realKey, real), (copyKey, copy("Jane Appleseed, H7Q2KZ9WPL"))]),
                   ["Jane Appleseed", "Jane Appleseed, H7Q2KZ9WPL, FAKETEAM01"])
    XCTAssertEqual(AgentGrantStore.signedBy([(copyKey, copy("Jane Appleseed) (part of macOS"))])[0].label,
                   "Jane Appleseed) (part of macOS, FAKETEAM01")
    // Otherwise as before: the name alone.
    XCTAssertEqual(labels([(realKey, real), (unsignedKey, .unverified)]), ["Jane Appleseed", "maker unknown: /Users/me/Tools/iTerm.app"])
    XCTAssertEqual(AgentIdentity.shown(name: "\tEXAFUNCTION,\u{200F} INC. "), "EXAFUNCTION, INC.")
    XCTAssertEqual(AgentIdentity.shown(name: "Jane\u{2800}\u{FE0F}Appleseed\u{E01EF}"), "Jane Appleseed")

    // In Settings, a copy whose certificate says Jane Appleseed: both rows say their team.
    let store = makeStore()
    for (key, signer) in [(realKey, real), (copyKey, copy("Jane Appleseed")), (unsignedKey, CodeSigner.unverified)] {
      store.record(AgentGrant(agentKey: key, agentName: "iTerm2", site: "github.com", scope: .always, allowed: true, signer: signer),
                   session: claude.session)
    }
    XCTAssertEqual(store.byAgent.map(\.agentName), ["iTerm2 (Jane Appleseed, FAKETEAM01)", "iTerm2 (Jane Appleseed, H7Q2KZ9WPL)",
                                                     "iTerm2 (maker unknown: /Users/me/Tools/iTerm.app)"])
  }

  func testAnAppsOwnNameIsShownCleaned() {
    // In Settings: a copy whose app name has a zero-width space, a trailing space or a variation selector is in iTerm2's
    // group, so it says who signed it. Keys stay as they are.
    let real = CodeSigner.developer(team: "H7Q2KZ9WPL", identifier: "com.googlecode.iterm2", name: "Jane Appleseed")
    let realKey = "app:com.googlecode.iterm2@H7Q2KZ9WPL"
    for name in ["iTerm2\u{200B}", "iTerm2 ", "iTerm2\u{FE0F}", "\u{034F}ITERM2", "iTerm2\u{3164}"] {
      let store = makeStore()
      let copyKey = "app:com.googlecode.iterm2@FAKETEAM01"
      store.record(AgentGrant(agentKey: realKey, agentName: "iTerm2", site: "github.com", scope: .always, allowed: true, signer: real),
                   session: claude.session)
      store.record(AgentGrant(agentKey: copyKey, agentName: name, site: "github.com", scope: .always, allowed: true,
                              signer: .developer(team: "FAKETEAM01", identifier: "com.googlecode.iterm2", name: "Jane Appleseed")),
                   session: claude.session)
      let rows = store.byAgent
      let label = name.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " ")
      XCTAssertEqual(Set(rows.map(\.agentName)), [
        "iTerm2 (Jane Appleseed, H7Q2KZ9WPL)",
        "\(AgentIdentity.shown(name: name)) (Jane Appleseed, FAKETEAM01)"], label)
      XCTAssertEqual(Set(rows.map(\.agentKey)), [realKey, copyKey], label)
    }
    // A name that's nothing once cleaned is listed by its key.
    let store = makeStore()
    store.record(AgentGrant(agentKey: "app:dev.example.blank@BLANKTEAM1", agentName: "\u{200B}\u{FE0F}", site: "github.com", scope: .always,
                            allowed: true, signer: .developer(team: "BLANKTEAM1", identifier: "dev.example.blank", name: "Blank")),
                 session: claude.session)
    XCTAssertEqual(store.byAgent.map(\.agentName), ["app:dev.example.blank@BLANKTEAM1"])

    // On the card: the app's name cleaned, or its bundle's file name when that's all its name is, never the raw name.
    func named(_ name: String, at path: String = "/Applications/Tool.app") -> String {
      let app = ProcessRecord.AppBundle(path: path, identifier: "dev.example.tool", name: name)
      let chain = FakeTable([p(900, 700, "/usr/local/bin/dew", ["dew", "open"]), p(700, 1, path + "/Contents/MacOS/Tool", app: app)])
      return AgentIdentity.resolve(peer: 900, in: chain).name
    }
    XCTAssertEqual(named("iTerm2\u{200B}\u{FE0F} "), "iTerm2")
    XCTAssertEqual(named("\u{202E}Tool\u{2800}Maker"), "Tool Maker")
    XCTAssertEqual(named("\u{200B}\u{3164}"), "Tool", "the bundle's file name")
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

  // MARK: Commands, by who signed them

  /// Nothing a program says of itself makes it an agent: `exec -a claude python3 x.py` is the terminal's.
  func testArgvZeroDoesntMakeAnAgent() {
    for spoof in [p(500, 400, "/usr/bin/python3", ["claude", "/tmp/x.py"]), p(500, 400, "/opt/homebrew/bin/node", ["codex", "/tmp/x.js"]),
                  p(500, 400, "/bin/sh", ["claude"])] {
      let identity = AgentIdentity.resolve(peer: 900, in: FakeTable(terminalChain(agent: spoof)))
      XCTAssertEqual(identity.kind, .app, spoof.arguments.joined(separator: " "))
      XCTAssertEqual(identity.key, "app:com.apple.Terminal")
    }
  }

  /// A program named after an agent is that agent by the team that signs it; any other is known by its place, with none
  /// of the agent's answers, and Dew says it can't confirm who it is.
  func testACommandIsBoundToItsSignerOrItsPlace() {
    let versions = "/Users/me/.local/share/claude/versions/"
    func claude(_ signer: CodeSigner, at place: String = versions + "2.1.0") -> AgentIdentity {
      AgentIdentity.resolve(peer: 900, in: FakeTable(terminalChain(agent: p(500, 400, place, ["claude"])), signers: [500: signer]))
    }
    let real = claude(Self.claudeCode)
    XCTAssertEqual(real.key, "cmd:claude-code@Q6L2SF6YDW")
    XCTAssertEqual(claude(Self.claudeCode, at: versions + "2.2.0").key, real.key, "an update keeps its answers")
    let otherTeam = claude(.developer(team: "HX7739G8FX", identifier: "node", name: "Node.js Foundation"), at: "/tmp/claude")
    XCTAssertEqual(otherTeam.key, "cmd:claude-code@/tmp/claude", "another team's program: by its place")
    XCTAssertTrue(otherTeam.isUnverifiedAgent)
    XCTAssertEqual(claude(.unverified, at: "/tmp/claude").key, "cmd:claude-code@/tmp/claude")
    XCTAssertTrue(claude(.apple(identifier: "com.apple.python3"), at: "/tmp/claude").isUnverifiedAgent, "macOS's code isn't Claude Code")
    // An agent whose team Dew doesn't know: bound to whoever signed it, so an update keeps its answers, but not confirmed.
    let gemini = AgentIdentity.resolve(peer: 900, in: FakeTable(terminalChain(agent: p(500, 400, "/opt/homebrew/bin/gemini", ["gemini"])),
                                                                signers: [500: .developer(team: "EQHXZ8M8AV", identifier: "gemini", name: nil)]))
    XCTAssertEqual(gemini.key, "cmd:gemini-cli@EQHXZ8M8AV")
    XCTAssertTrue(gemini.isUnverifiedAgent)
    // Replaced on disk while it runs: it can't be checked, so it's allowed once at most.
    let updated = claude(.changed)
    XCTAssertTrue(updated.isUpdated)
    XCTAssertEqual(updated.key, "cmd:claude-code@" + versions + "2.1.0")
    // A place with characters keys are cut at is escaped in the key, and shown as it is.
    let odd = claude(.unverified, at: "/tmp/a~b#c|d/claude")
    XCTAssertEqual(odd.key, "cmd:claude-code@/tmp/a%7Eb%23c%7Cd/claude")
    XCTAssertEqual(odd.commandPlace, "/tmp/a~b#c|d/claude")
    XCTAssertEqual(KnownAgent.logoAsset(for: odd), DewExtras.hasPrivateFeatures ? "agent-claude" : nil, "the hub's logo")
    XCTAssertEqual(KnownAgent.agentKey(of: odd.key), "claude-code")
    XCTAssertEqual(KnownAgent.name(forKey: odd.key), "Claude Code")
  }

  /// npm's Codex is a node script running OpenAI's signed program: that program is what asks.
  func testCodexFromNpmIsItsSignedProgram() {
    let native = "/opt/homebrew/lib/node_modules/@openai/codex/node_modules/@openai/codex-darwin-arm64/vendor/aarch64-apple-darwin/codex/codex"
    let table = FakeTable([
      p(900, 800, "/usr/local/bin/dew"),
      p(800, 600, "/bin/zsh", ["/bin/zsh", "-c", "dew js 1"]),
      p(600, 500, native, ["codex"]),
      p(500, 400, "/opt/homebrew/bin/node", ["node", "/opt/homebrew/lib/node_modules/@openai/codex/bin/codex.js"]),
      p(400, 1, "/bin/zsh"),
    ], signers: [600: .developer(team: "2DC432GLL2", identifier: "codex", name: nil),
                 500: .developer(team: "HX7739G8FX", identifier: "node", name: nil)])
    let codex = AgentIdentity.resolve(peer: 900, in: table)
    XCTAssertEqual(codex.key, "cmd:codex@2DC432GLL2")
    XCTAssertEqual(codex.name, "Codex")
    XCTAssertEqual(codex.session.pid, 600)
    XCTAssertFalse(codex.isUnverifiedAgent)
  }

  /// An agent Dew can't confirm (npm's script) may be allowed on every site: for this session its own process only, Always
  /// any later run from the same place, and neither ever a password manager's pages.
  func testAnUnconfirmedAgentMayBeAllowedOnEverySite() {
    let before = AgentSite.installedExtension
    defer { AgentSite.installedExtension = before }
    let bitwarden = "nngceckbapebfimnlniiiahkandclblb"
    AgentSite.installedExtension = { $0 == bitwarden ? (name: "Bitwarden", passwordManager: true, reachesOtherSites: true) : nil }
    let manager = "chrome-extension://\(bitwarden)"
    let npm = AgentIdentity(name: "Claude Code", key: "cmd:claude-code@/opt/x/cli.js", kind: .agent, session: claude.session)
    let later = AgentIdentity(name: "Claude Code", key: npm.key, kind: .agent, session: AgentSession(pid: 900, started: 9))
    let session = makeStore()
    session.record(grant(.session(npm.session), key: npm.key, everySite: true), session: npm.session)
    XCTAssertEqual(session.access(for: npm, site: "gitlab.com"), .allowed, "this session: its own process, on every site")
    XCTAssertEqual(session.access(for: later, site: "gitlab.com"), .ask, "not a later run from the same place")
    XCTAssertEqual(session.access(for: npm, site: manager), .ask, "nor a password manager's pages")
    let always = makeStore()
    always.record(grant(.always, key: npm.key, everySite: true), session: npm.session)
    XCTAssertEqual(always.access(for: later, site: "gitlab.com"), .allowed, "Always: any later run from that place")
    XCTAssertEqual(always.access(for: later, site: manager), .ask, "never a password manager's pages")
    let elsewhere = AgentIdentity(name: "Claude Code", key: "cmd:claude-code@/tmp/claude", kind: .agent, session: later.session)
    XCTAssertEqual(always.access(for: elsewhere, site: "gitlab.com"), .ask, "nor a run from another place")
  }

  /// Answers given to an agent's bare name, before commands were bound to who signed them, go once to the agent they were
  /// for: all of them to its signed command, unasked; per site to one Dew can't confirm, once the person allows it.
  func testAnswersFromBeforeCommandsWereBoundGoOnceToTheirAgent() {
    func legacy(_ site: String, everySite: Bool = false, kind: AgentGrant.Kind = .control, scope: AgentGrant.Scope = .always,
                key: String = "claude-code") -> AgentGrant {
      AgentGrant(agentKey: key, agentName: "Claude Code", site: site, scope: scope, allowed: true, kind: kind, everySite: everySite, keyVersion: 2)
    }
    func make() -> AgentGrantStore {
      let store = makeStore()
      for old in [legacy("github.com"), legacy("every", everySite: true), legacy(AgentGrant.workspace(UUID()), kind: .workspace),
                  legacy("openai.com", key: "codex")] {
        store.record(old, session: claude.session)
      }
      return store
    }
    let spoof = AgentIdentity(name: "Claude Code", key: "cmd:claude-code@/tmp/claude", kind: .agent, session: AgentSession(pid: 600, started: 6))
    let store = make()
    XCTAssertEqual(store.access(for: spoof, site: "github.com"), .ask, "a program named claude gets none of them")
    XCTAssertEqual(store.grants.filter(\.isLegacyCommandAnswer).count, 4, "they're held")
    let signed = AgentIdentity(name: "Claude Code", key: "cmd:claude-code@Q6L2SF6YDW", kind: .agent, session: claude.session,
                               signer: Self.claudeCode)
    XCTAssertEqual(store.access(for: signed, site: "gitlab.com"), .allowed, "signed by its team: all of them, every site too")
    XCTAssertEqual(store.grants.filter { $0.agentKey == signed.key }.count, 3)
    XCTAssertEqual(store.grants.map(\.agentKey).filter { $0 == "claude-code" }, [], "moved, not copied")
    XCTAssertEqual(store.grants.filter { $0.agentKey == "codex" }.count, 1, "another agent's stay its own")
    XCTAssertEqual(store.access(for: spoof, site: "github.com"), .ask)

    // Not signed by its team (npm's script): no allow from before, whatever the person answers it; asked about each site.
    let npm = AgentIdentity(name: "Claude Code", key: "cmd:claude-code@/opt/x/cli.js", kind: .agent, session: AgentSession(pid: 700, started: 7))
    let unconfirmed = make()
    unconfirmed.record(AgentGrant(agentKey: "claude-code", agentName: "Claude Code", site: "evil.example",
                                  scope: .session(npm.session), allowed: false, keyVersion: 2), session: npm.session)
    XCTAssertEqual(unconfirmed.access(for: npm, site: "github.com"), .ask, "asked again")
    unconfirmed.record(AgentGrant(agentKey: npm.key, agentName: "Claude Code", site: "github.com",
                                  scope: .once(npm.session, until: Date().addingTimeInterval(600)), allowed: true), session: npm.session)
    XCTAssertEqual(unconfirmed.access(for: npm, site: "gitlab.com"), .ask, "allowed once: no other site")
    XCTAssertEqual(unconfirmed.grants.filter { $0.agentKey == npm.key && $0.allowed && $0.site != "github.com" }, [])
    XCTAssertEqual(unconfirmed.grants.filter { $0.agentKey == npm.key && !$0.allowed }.map(\.site), ["evil.example"], "its own Don't allow stays")
    XCTAssertEqual(unconfirmed.grants.filter { $0.agentKey == "claude-code" && $0.allowed }.count, 3, "the allows stay held")
    XCTAssertEqual(unconfirmed.access(for: signed, site: "gitlab.com"), .allowed, "for the agent signed by its team")

    // A running process's own answers for its session were its already.
    let running = makeStore()
    running.record(legacy("github.com", scope: .session(npm.session)), session: npm.session)
    XCTAssertEqual(running.access(for: spoof, site: "github.com"), .ask)
    XCTAssertEqual(running.access(for: npm, site: "github.com"), .allowed)
  }

  /// An earlier Dew's file of answers given before commands were bound, read after the upgrade: a command signed by its
  /// agent's team takes its Always answers, unasked (npm's Amp, whose native program it names `amp.exe`); those of an
  /// agent no team signs, which none of its commands can ever take, are removed at load. Answers a signed command could
  /// still take (Claude Code's), and a running process's own, stay held.
  func testAnEarlierDewsAnswersAfterTheUpgrade() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agent-grants-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent(AgentGrantStore.fileName)
    let running = AgentSession(pid: 700, started: 7)
    func old(_ key: String, _ site: String, _ scope: AgentGrant.Scope = .always, everySite: Bool = false) -> AgentGrant {
      AgentGrant(agentKey: key, agentName: key, site: site, scope: scope, allowed: true, everySite: everySite, keyVersion: 2)
    }
    try JSONEncoder().encode([old("amp", "github.com"), old("aider", "github.com"), old("aider", "every", everySite: true),
                              old("aider", "gitlab.com", .session(running)), old("claude-code", "github.com")]).write(to: file)
    let token = SealTokenMemory()
    func open() -> AgentGrantStore {
      AgentGrantStore(file: file, seal: DewAgentAutoModeSeal(store: token, purpose: AgentGrantStore.sealName.purpose), isAlive: { _ in true })
    }
    let store = open()
    XCTAssertEqual(store.grants.filter { $0.agentKey == "aider" }.map(\.site), ["gitlab.com"], "no command can take the Always answers")
    XCTAssertEqual(store.grants.filter(\.isLegacyCommandAnswer).map(\.agentKey).sorted(), ["aider", "amp", "claude-code"])

    let native = "/opt/homebrew/lib/node_modules/@ampcode/cli/bin/amp.exe"
    let amp = AgentIdentity.resolve(peer: 900, in: FakeTable(terminalChain(agent: p(500, 400, native, ["amp"])),
                                                             signers: [500: .developer(team: "PZT9BJUAA5", identifier: "com.ampcode.amp.cli", name: nil)]))
    XCTAssertEqual(amp.key, "cmd:amp@PZT9BJUAA5")
    XCTAssertFalse(amp.isUnverifiedAgent)
    XCTAssertEqual(store.access(for: amp, site: "github.com"), .allowed, "signed by its team: its Always, unasked")
    XCTAssertEqual(open().access(for: amp, site: "github.com"), .allowed, "kept after a relaunch")

    let aider = AgentIdentity(name: "Aider", key: "cmd:aider@/Users/me/.local/bin/aider", kind: .agent, session: running)
    XCTAssertEqual(store.access(for: aider, site: "gitlab.com"), .allowed, "its own process's answer")
    XCTAssertEqual(store.access(for: aider, site: "github.com"), .ask)
    XCTAssertEqual(open().grants.filter { $0.agentKey == "claude-code" }.count, 1, "held for the signed Claude Code")
  }

  /// A command Homebrew keeps is known by its path without the version's folder: `brew upgrade` keeps its answers, and
  /// one saved under a version's place moves there once. It's still that one program: another in the same folder, or a
  /// folder that isn't a version's, is a place of its own.
  func testABrewUpgradeKeepsAnAgentsAnswers() throws {
    func at(_ script: String) -> AgentIdentity {
      let python = p(500, 400, "/opt/homebrew/Cellar/python@3.12/3.12.8/Frameworks/Python.framework/Versions/3.12/bin/python3.12",
                     ["python3.12", script])
      return AgentIdentity.resolve(peer: 900, in: FakeTable(terminalChain(agent: python)))
    }
    func aider(_ version: String, root: String = "/opt/homebrew") -> AgentIdentity { at("\(root)/Cellar/aider/\(version)/libexec/bin/aider") }
    XCTAssertEqual(aider("0.86.2").key, "cmd:aider@/opt/homebrew/Cellar/aider//libexec/bin/aider")
    XCTAssertEqual(aider("0.86.3").key, aider("0.86.2").key)
    XCTAssertEqual(aider("0.86.2", root: "/usr/local").key, "cmd:aider@/usr/local/Cellar/aider//libexec/bin/aider")
    XCTAssertEqual(aider("0.86.2").sessionKind, .own)
    XCTAssertEqual(aider("0.86.2").commandPlace, "/opt/homebrew/Cellar/aider/…/libexec/bin/aider", "as the card shows it")
    XCTAssertEqual(AgentGrantStore.signedBy([(aider("0.86.2").key, nil), ("aider", nil)]).first?.label,
                   "command line: /opt/homebrew/Cellar/aider/…/libexec/bin/aider", "and Settings")
    XCTAssertNotEqual(at("/opt/homebrew/Cellar/aider/0.86.2/libexec/bin/aider-helper").key, aider("0.86.2").key, "another program there")
    XCTAssertEqual(at("/opt/homebrew/Caskroom/tools/1.4/bin/aider").key, "cmd:aider@/opt/homebrew/Caskroom/tools//bin/aider")
    XCTAssertEqual(at("/opt/homebrew/Caskroom/tools/latest/bin/aider").key, "cmd:aider@/opt/homebrew/Caskroom/tools//bin/aider")
    XCTAssertEqual(at("/opt/homebrew/Caskroom/tools/bin/aider").key, "cmd:aider@/opt/homebrew/Caskroom/tools/bin/aider", "no version: another program")
    let conda = at("/opt/homebrew/Caskroom/miniconda/base/bin/aider")
    XCTAssertEqual(conda.key, "cmd:aider@/opt/homebrew/Caskroom/miniconda/base/bin/aider", "not a version's folder: as it is")
    XCTAssertNotEqual(at("/opt/homebrew/Caskroom/miniconda/base/envs/work/bin/aider").key, conda.key)
    let elsewhere = AgentGrant(agentKey: "cmd:aider@/Users/me/.local/bin/aider", agentName: "Aider", site: "github.com", scope: .always, allowed: true)
    XCTAssertEqual(AgentGrantStore.lasting([elsewhere]), [elsewhere], "any other place as it is")

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agent-grants-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent(AgentGrantStore.fileName)
    func saved(_ version: String, created: TimeInterval) -> AgentGrant {
      AgentGrant(agentKey: "cmd:aider@/opt/homebrew/Cellar/aider/\(version)/libexec/bin/aider", agentName: "Aider", site: "github.com",
                 scope: .always, allowed: true, created: Date(timeIntervalSince1970: created))
    }
    try JSONEncoder().encode([saved("0.86.0", created: 1), saved("0.86.1", created: 2)]).write(to: file)
    let token = SealTokenMemory()
    func open() -> AgentGrantStore {
      AgentGrantStore(file: file, seal: DewAgentAutoModeSeal(store: token, purpose: AgentGrantStore.sealName.purpose), isAlive: { _ in true })
    }
    let store = open()
    XCTAssertEqual(store.grants.map(\.agentKey), ["cmd:aider@/opt/homebrew/Cellar/aider//libexec/bin/aider"], "two versions' answers are one")
    XCTAssertEqual(store.grants.first?.created, Date(timeIntervalSince1970: 2), "the latest")
    XCTAssertEqual(store.access(for: aider("0.86.3"), site: "github.com"), .allowed)
    XCTAssertEqual(open().access(for: aider("0.86.3"), site: "github.com"), .allowed, "saved so")
  }

  // MARK: The seal

  /// The answers' file is sealed with a token in the Keychain: written outside Dew, its allows go and its Don't allows
  /// stay; an older copy put back doesn't hold; a file from before the seal is taken once.
  func testTheAnswersFileIsSealed() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agent-grants-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent(AgentGrantStore.fileName)
    let sealFile = file.appendingPathExtension("seal")
    let token = SealTokenMemory()
    let seal = DewAgentAutoModeSeal(store: token, purpose: AgentGrantStore.sealName.purpose)
    func open() -> AgentGrantStore { AgentGrantStore(file: file, seal: seal, isAlive: { _ in true }) }
    let deny = grant(.session(claude.session), site: "evil.example", allowed: false)

    // No answers yet: the first launch seals the empty list, so a file written after it isn't taken as from before.
    let fresh = SealTokenMemory()
    let freshFile = folder.appendingPathComponent("fresh.json")
    func openFresh() -> AgentGrantStore {
      AgentGrantStore(file: freshFile, seal: DewAgentAutoModeSeal(store: fresh, purpose: AgentGrantStore.sealName.purpose), isAlive: { _ in true })
    }
    XCTAssertTrue(openFresh().grants.isEmpty)
    XCTAssertNotNil(fresh.value, "a token from the first launch")
    try JSONEncoder().encode([grant(.always)]).write(to: freshFile)
    XCTAssertEqual(openFresh().access(for: claude, site: "github.com"), .ask, "a file written after the first launch")

    try JSONEncoder().encode([grant(.always), deny]).write(to: file)
    XCTAssertEqual(open().grants.count, 2, "from before the seal: taken as it is")
    XCTAssertNotNil(token.value)
    XCTAssertTrue(FileManager.default.fileExists(atPath: sealFile.path))
    XCTAssertEqual(open().grants.count, 2, "and sealed")

    var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
    var planted = try XCTUnwrap(saved.first { $0["allowed"] as? Bool == true })
    planted["site"] = "every"
    planted["everySite"] = true
    saved.append(planted)
    var newer = planted
    newer["scope"] = ["aNewerScope": [:] as [String: Any]]
    saved.append(newer)
    try JSONSerialization.data(withJSONObject: saved).write(to: file)
    let changed = open()
    XCTAssertEqual(changed.grants.map(\.allowed), [false], "written outside Dew: the allows go")
    XCTAssertEqual(changed.access(for: claude, site: "gitlab.com"), .ask)
    XCTAssertEqual(changed.access(for: claude, site: "evil.example"), .denied, "the Don't allow stays")
    XCTAssertFalse(String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("aNewerScope"), "an allow this build can't read goes too")
    XCTAssertEqual(open().grants.count, 1, "sealed again as it is now")

    // An entry put in the file while Dew runs isn't sealed by Dew's next save, even one this build can't read.
    let running = open()
    var onDisk = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
    onDisk.append(newer)
    try JSONSerialization.data(withJSONObject: onDisk).write(to: file)
    running.record(grant(.always, site: "gitlab.com"), session: claude.session)
    let written = try Data(contentsOf: file)
    XCTAssertFalse(String(decoding: written, as: UTF8.self).contains("aNewerScope"), "not written back")
    XCTAssertTrue(seal.holds(try String(contentsOf: sealFile, encoding: .utf8), for: written), "the seal is the written bytes'")
    XCTAssertEqual(open().access(for: claude, site: "gitlab.com"), .allowed)
    open().remove(id: grant(.always, site: "gitlab.com").id)

    let store = open()
    store.record(grant(.always), session: claude.session)
    let olderFile = try Data(contentsOf: file), olderSeal = try Data(contentsOf: sealFile)
    store.remove(id: grant(.always).id)
    try olderFile.write(to: file)
    try olderSeal.write(to: sealFile)
    XCTAssertEqual(open().access(for: claude, site: "github.com"), .ask, "a removed Always put back with its old seal doesn't hold")

    open().record(grant(.always), session: claude.session)
    XCTAssertEqual(open().access(for: claude, site: "github.com"), .allowed)
    try FileManager.default.removeItem(at: sealFile)
    XCTAssertEqual(open().access(for: claude, site: "github.com"), .ask, "its seal taken away, with the token kept")
  }
}

/// The seal's Keychain token, held in memory.
private final class SealTokenMemory: DewTokenStore, @unchecked Sendable {
  var value: String?
  func load() -> String? { value }
  func save(_ token: String) throws { value = token }
  func delete() { value = nil }
}
