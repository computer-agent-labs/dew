import Foundation

/// Who is on the other end of a `dew` connection: the agent behind the process that
/// connected (Claude Code, Codex, Cursor…), else the app that ran it (Terminal, iTerm2, VS Code…). Decided by the app from
/// the socket's peer and its parents (`AgentIdentity.resolve`); nothing the client says about itself counts.
public struct AgentIdentity: Sendable, Hashable, Codable {
  public enum Kind: String, Sendable, Codable {
    /// A known agent: Claude Code, Codex, Gemini CLI, Cursor, the Claude app…
    case agent
    /// No agent found: the app it ran in (Terminal, iTerm2, VS Code, Dew itself in a test run).
    case app
    /// Neither: the outermost program found (tmux, sshd, cron…).
    case unknown
  }

  /// What the person sees: "Claude Code", "Codex", "Terminal", "tmux".
  public var name: String
  /// The same agent across runs, for grants that last: "claude-code", "app:com.googlecode.iterm2", "exe:tmux".
  public var key: String
  /// Dew Agent's key (`dewAgent`): its answers in Agent access are filed under it.
  public static let dewAgentKey = "dewAgent"
  /// Dew Agent, Dew's own assistant (in Dew's own build), as a caller of Dew's commands. Asked about each site like any
  /// agent, with answers of its own in Agent access (key `dewAgent`), marked on the pages it acts on and stopped by Stop.
  /// Kind `app`, not `agent`: it works in the person's own workspace, so it gets no automatic session workspace
  /// (`DewCaller.getsAutomaticSession`). "This session" is Dew's own process: until Dew quits.
  public static func dewAgent(process: AgentSession) -> AgentIdentity {
    AgentIdentity(name: "Dew Agent", key: dewAgentKey, kind: .app, session: process, sessionKind: .own)
  }

  /// Dew Agent in this process (read once: the same pid and start time for as long as Dew runs).
  public static let dewAgent: AgentIdentity = {
    let pid = getpid()
    let started = LiveProcessTable().process(pid)?.started ?? Date().timeIntervalSince1970
    return dewAgent(process: AgentSession(pid: pid, started: started))
  }()

  public var kind: Kind
  /// The process whose lifetime is "this session" (`AgentSession`).
  public var session: AgentSession
  /// What that process is, for saying what "this session" means.
  public var sessionKind: SessionKind
  public var bundleIdentifier: String?
  /// The code-signing team of the agent's process, when it's signed (informational: names can be copied, signatures less so).
  public var signedBy: String?
  /// One of several runs inside the same process, each stopped on its own: a Dew Agent chat. Its Stop, marker and row in the
  /// menu bar are its own (`DewCaller.processKey`); grants stay the agent's (`key`). Nil for an agent's own process.
  public var run: String?
  /// What the person sees of that run beside the agent's name, in the menu bar and on the marker ("Dew Agent · Shopping"):
  /// the chat's workspace. Not part of who it is: grants and Stop never read it.
  public var runTitle: String?
  /// "This session" is one run of a shortcut: Shortcuts runs each in a process of its own (`LiveProcessTable.shortcutsRunners`),
  /// which ends with the run. What the question says a session is (`AgentPermissionModalView.sessionText`).
  public var sessionIsShortcutRun: Bool {
    get { shortcutRun == true }
    set { shortcutRun = newValue ? true : nil }
  }
  /// Stored optional, so an identity saved before it existed still reads back (synthesized `Codable` requires every
  /// non-optional stored property's key, default value or not).
  private var shortcutRun: Bool?

  public enum SessionKind: String, Sendable, Codable {
    /// The agent's own process: the session lasts until it quits.
    case own
    /// What an app started for it (a terminal's tab, an MCP server of the Claude app): until that closes.
    case started
    /// Nothing that lasts: a `dew` whose shell is gone (its parent is launchd). It can't be told apart from any other
    /// such program, so it gets no answer that outlives the question (`AgentPermissions.answer`).
    case none
  }

  public init(name: String, key: String, kind: Kind, session: AgentSession, sessionKind: SessionKind = .own,
              bundleIdentifier: String? = nil, signedBy: String? = nil, run: String? = nil) {
    self.name = name; self.key = key; self.kind = kind; self.session = session; self.sessionKind = sessionKind
    self.bundleIdentifier = bundleIdentifier; self.signedBy = signedBy; self.run = run
  }
}

/// One process, for as long as it lives: a pid alone can be reused, a pid and its start time can't.
public struct AgentSession: Sendable, Hashable, Codable {
  public var pid: Int32
  /// When the process started, in seconds since 1970 (microseconds kept).
  public var started: TimeInterval

  public init(pid: Int32, started: TimeInterval) { self.pid = pid; self.started = started }

  /// Whether this process is still running.
  public func isAlive(in table: some ProcessTable) -> Bool {
    guard let record = table.process(pid) else { return false }
    return abs(record.started - started) < 0.001
  }
}

/// A process as the parent walk sees it.
public struct ProcessRecord: Sendable, Hashable {
  public var pid: Int32
  public var parent: Int32
  /// Its executable's path. Empty when neither the kernel nor LaunchServices gave one (`LiveProcessTable.identify`): such
  /// a process can't be told by name, since its arguments are whatever it says.
  public var path: String
  /// Its arguments, `argv[0]` first (empty when they can't be read).
  public var arguments: [String]
  public var started: TimeInterval
  /// The app it runs as (`LiveProcessTable.app(containing:)`): a helper app inside `Cursor.app/Contents/Frameworks/…` is
  /// Cursor's; a tool an app carries (`Dew.app/Contents/Helpers/dew`) has none.
  public var app: AppBundle?

  public struct AppBundle: Sendable, Hashable {
    public var path: String
    public var identifier: String?
    public var name: String
    /// A process that runs one piece of the app's work for it, not the app itself: a Shortcuts runner
    /// (`LiveProcessTable.shortcutsRunners`), whose session is that one run (`AgentIdentity.sessionIsShortcutRun`).
    public var isRunner = false
    public init(path: String, identifier: String?, name: String, isRunner: Bool = false) {
      self.path = path; self.identifier = identifier; self.name = name; self.isRunner = isRunner
    }
  }

  public init(pid: Int32, parent: Int32, path: String, arguments: [String] = [], started: TimeInterval, app: AppBundle? = nil) {
    self.pid = pid; self.parent = parent; self.path = path; self.arguments = arguments; self.started = started; self.app = app
  }
}

/// The processes running now (`LiveProcessTable`), or a made-up table in tests.
public protocol ProcessTable: Sendable {
  func process(_ pid: Int32) -> ProcessRecord?
  /// The code-signing team of a running process, if it's signed and valid.
  func signingTeam(ofProcess pid: Int32) -> String?
}

extension ProcessTable {
  public func signingTeam(ofProcess pid: Int32) -> String? { nil }
}

// MARK: - Known agents

/// Agents Dew knows by name. A process is one when its executable (or, run by an interpreter such as node, its script)
/// has one of `executables` as its name, when its path or script has one of `markers` in it, or when it's inside an app
/// with one of `bundleIdentifiers`.
public struct KnownAgent: Sendable {
  public var key: String
  public var name: String
  var executables: [String] = []
  var markers: [String] = []
  var bundleIdentifiers: [String] = []
  /// An app that runs other programs for its agent (the Claude app's MCP servers, a shell in Cursor's terminal): what it
  /// started is the session, as for any app. Otherwise the agent's own process is.
  var runsOthers = false

  public static let all: [KnownAgent] = [
    KnownAgent(key: "claude-code", name: "Claude Code", executables: ["claude"], markers: ["@anthropic-ai/claude-code", "/claude/versions/"],
               bundleIdentifiers: ["com.anthropic.claude-code"]),
    KnownAgent(key: "codex", name: "Codex", executables: ["codex"], markers: ["@openai/codex"], bundleIdentifiers: ["com.openai.codex"], runsOthers: true),
    KnownAgent(key: "gemini-cli", name: "Gemini CLI", executables: ["gemini"], markers: ["@google/gemini-cli"]),
    KnownAgent(key: "cursor", name: "Cursor", executables: ["cursor-agent"], bundleIdentifiers: ["com.todesktop.230313mzl4w4u92"], runsOthers: true),
    KnownAgent(key: "copilot", name: "GitHub Copilot", executables: ["copilot"], markers: ["@github/copilot"]),
    KnownAgent(key: "opencode", name: "OpenCode", executables: ["opencode"], markers: ["opencode-ai"]),
    KnownAgent(key: "amp", name: "Amp", executables: ["amp"], markers: ["@sourcegraph/amp"]),
    KnownAgent(key: "aider", name: "Aider", executables: ["aider"], markers: ["aider-chat"]),
    KnownAgent(key: "goose", name: "Goose", executables: ["goose"], bundleIdentifiers: ["com.block.goose"], runsOthers: true),
    KnownAgent(key: "qwen-code", name: "Qwen Code", executables: ["qwen"], markers: ["@qwen-code/qwen-code"]),
    KnownAgent(key: "cline", name: "Cline", executables: ["cline"]),
    KnownAgent(key: "droid", name: "Factory Droid", executables: ["droid"]),
    KnownAgent(key: "openclaw", name: "OpenClaw", executables: ["openclaw"], markers: ["openclaw"]),
    KnownAgent(key: "hermes-agent", name: "Hermes Agent", executables: ["hermes"], markers: ["hermes-agent"]),
    KnownAgent(key: "claude", name: "Claude", bundleIdentifiers: ["com.anthropic.claudefordesktop"], runsOthers: true),
    KnownAgent(key: "chatgpt", name: "ChatGPT", bundleIdentifiers: ["com.openai.chat"], runsOthers: true),
    KnownAgent(key: "windsurf", name: "Windsurf", bundleIdentifiers: ["com.exafunction.windsurf"], runsOthers: true),
    KnownAgent(key: "kiro", name: "Kiro", bundleIdentifiers: ["dev.kiro.desktop"], runsOthers: true),
  ]

  /// Programs that run a script named in their arguments: the script is what to look at.
  static let interpreters: Set<String> = ["node", "bun", "deno", "python", "ruby", "perl"]

  /// Names a process goes by: its executable's, its `argv[0]`'s, and an interpreter's script's.
  static func names(of process: ProcessRecord) -> [String] {
    var names = [process.path, process.arguments.first ?? ""].map { ($0 as NSString).lastPathComponent }
    if let script = script(of: process) { names.append((script as NSString).lastPathComponent) }
    return names.filter { !$0.isEmpty }.map { $0.lowercased() }
  }

  /// The script an interpreter runs: its first argument that isn't an option.
  static func script(of process: ProcessRecord) -> String? {
    let executable = ((process.path.isEmpty ? process.arguments.first ?? "" : process.path) as NSString).lastPathComponent.lowercased()
    // "python3.12" is python.
    guard interpreters.contains(String(executable.prefix { !$0.isNumber && $0 != "." })) else { return nil }
    return process.arguments.dropFirst().first { !$0.hasPrefix("-") }
  }

  /// By the app it's in (Claude Code's own `claude.app` in the Claude app's support folder, Cursor's helpers).
  func matchesByApp(_ process: ProcessRecord) -> Bool {
    process.app?.identifier.map(bundleIdentifiers.contains) == true
  }

  /// By the program itself.
  func matchesByName(_ process: ProcessRecord) -> Bool {
    // A process whose executable is unknown is matched by nothing it says about itself: the Claude app, say, isn't
    // taken for Claude Code's `claude` by its argv[0].
    guard !process.path.isEmpty else { return false }
    // A versioned or per-platform build ("codex-aarch64-apple-darwin") counts; text in other arguments (a prompt) doesn't.
    let names = Self.names(of: process)
    if names.contains(where: { name in executables.contains { name == $0 || name.hasPrefix($0 + "-") } }) { return true }
    let places = [process.path, Self.script(of: process) ?? ""].map { $0.lowercased() }
    return markers.contains { marker in places.contains { $0.contains(marker.lowercased()) } }
  }
}

// MARK: - The parent walk

extension AgentIdentity {
  /// Programs that aren't an app or an agent but are worth naming when they're all there is.
  static let programNames: [String: String] = ["sshd": "SSH", "sshd-session": "SSH", "tmux": "tmux", "screen": "screen", "cron": "cron"]

  /// Works out who is behind `peer` (the process that connected): walks up its parents to the first known agent, else
  /// the first app, else names the outermost program. "This session" is the agent's process; for an app, the process it
  /// started (a terminal's tab, a mini-window's helper), so each terminal tab is a session of its own.
  public static func resolve(peer: Int32, in table: some ProcessTable) -> AgentIdentity {
    var chain: [ProcessRecord] = []
    var pid = peer
    var seen: Set<Int32> = []
    while pid > 1, chain.count < 64, seen.insert(pid).inserted, let record = table.process(pid) {
      chain.append(record)
      pid = record.parent
    }
    guard let first = chain.first else {
      return AgentIdentity(name: "an unknown program", key: "unknown", kind: .unknown, session: AgentSession(pid: peer, started: 0),
                           sessionKind: .none)
    }

    for (index, process) in chain.enumerated() {
      // The `dew` tool is never the agent, whatever it calls itself (`exec -a claude dew …`).
      if index == 0, Self.isDewTool(process) { continue }
      // A process that can't be told (no path, no app: an agent whose running executable was deleted, by an update or an
      // `rm`) ends the walk. Going on would hand it its terminal's answers and session.
      if process.path.isEmpty && process.app == nil {
        return AgentIdentity(name: "an unknown program", key: "unknown", kind: .unknown, session: first.sessionValue, sessionKind: .none)
      }
      // An app's bundle id comes first: the Claude app's executable is named Claude, and isn't Claude Code.
      let byApp = KnownAgent.all.first { $0.matchesByApp(process) }
      guard let agent = byApp ?? KnownAgent.all.first(where: { $0.matchesByName(process) }) else { continue }
      let runsOthers = byApp?.runsOthers == true
      let sessionProcess = runsOthers ? process.app.map { session(below: $0, from: index, in: chain) } ?? process : process
      return AgentIdentity(name: agent.name, key: agent.key, kind: .agent, session: sessionProcess.sessionValue,
                           sessionKind: runsOthers && sessionProcess.pid != process.pid ? .started : .own,
                           bundleIdentifier: process.app?.identifier, signedBy: table.signingTeam(ofProcess: process.pid))
    }

    if let index = chain.firstIndex(where: { $0.app != nil }), let app = chain[index].app {
      let top = chain[index...].prefix { $0.app?.path == app.path }.last ?? chain[index]
      // A shortcut's run: the runner's own process (Run AppleScript sends from it), or what it started (Run Shell Script's
      // shell). Never the Shortcuts app above it, were it there: that would outlast the run.
      let sessionProcess = app.isRunner && index == 0 ? chain[index] : session(below: app, from: index, in: chain)
      var identity = AgentIdentity(name: app.name, key: "app:" + (app.identifier ?? app.path), kind: .app,
                                   session: sessionProcess.sessionValue, sessionKind: index > 0 ? .started : .own,
                                   bundleIdentifier: app.identifier,
                                   signedBy: table.signingTeam(ofProcess: top.pid))
      identity.sessionIsShortcutRun = app.isRunner
      return identity
    }

    let outermost = chain.last ?? first
    // Only the tool itself, its shell gone: nothing to name, and nothing that lasts.
    if chain.count == 1 {
      return AgentIdentity(name: "an unknown program", key: "unknown", kind: .unknown, session: first.sessionValue, sessionKind: .none)
    }
    // Named by its executable only: one whose executable is unknown isn't named by its arguments.
    let name = (outermost.path as NSString).lastPathComponent
    // tmux, screen, SSH and cron are worth naming and last; any other program at the top (an `sh -c` whose parent went)
    // is shared by every such chain: no session, and no lasting answer.
    return AgentIdentity(name: programNames[name] ?? (name.isEmpty ? "an unknown program" : name), key: "exe:" + (name.isEmpty ? "unknown" : name),
                         kind: .unknown, session: outermost.sessionValue, sessionKind: programNames[name] != nil ? .own : .none,
                         signedBy: table.signingTeam(ofProcess: outermost.pid))
  }

  /// Who sent an Apple event (AppleScript's `execute` and `dew`): `resolve` from the
  /// sender's pid, except that an `osascript` an app started for the one script isn't "this session": Raycast, Alfred and
  /// Keyboard Maestro start one per script, so its answer would end with every run. The app's own process is the session
  /// then, as an app sending the event itself is. A terminal's `osascript` stays its tab's (`resolve`), an agent's its own.
  public static func resolve(appleEventSender pid: Int32, in table: some ProcessTable) -> AgentIdentity {
    var identity = resolve(peer: pid, in: table)
    guard identity.kind == .app, let sender = table.process(pid), (sender.path as NSString).lastPathComponent == "osascript"
    else { return identity }
    // Up to the app, through what it runs scripts from (Raycast's extensions run theirs from its own Node, outside
    // Raycast.app). A shell on the way is a terminal's tab, or a shell script's one run: that stays the session.
    var process = table.process(sender.parent)
    var seen: Set<Int32> = [pid]
    while let current = process, current.app == nil, current.pid > 1, seen.insert(current.pid).inserted {
      if isShell(current) { return identity }
      process = table.process(current.parent)
    }
    guard let first = process, let app = first.app else { return identity }
    // The app's outermost process (a helper's app above it is the same app). Not for a Shortcuts runner: its session is
    // its one run, never the Shortcuts app above it, as in `resolve(peer:)`.
    var top = first
    while !app.isRunner, let parent = table.process(top.parent), parent.app?.path == app.path, seen.insert(parent.pid).inserted {
      top = parent
    }
    identity.session = top.sessionValue
    identity.sessionKind = .own
    return identity
  }

  /// A shell, or the `login` a terminal starts each tab's shell with.
  static func isShell(_ process: ProcessRecord) -> Bool {
    let name = (process.path as NSString).lastPathComponent.lowercased()
    return ["login", "sh", "bash", "zsh", "fish", "dash", "ksh", "tcsh", "csh", "nu", "tmux", "screen"].contains(name)
  }

  /// The `dew` command line tool (by its executable, not by what it says its name is).
  static func isDewTool(_ process: ProcessRecord) -> Bool {
    (process.path as NSString).lastPathComponent.lowercased() == "dew"
  }

  /// The process an app started on the way to the peer (the one just below the app's lowest process in the chain), or
  /// the app's own process when the peer is in the app.
  static func session(below app: ProcessRecord.AppBundle, from index: Int, in chain: [ProcessRecord]) -> ProcessRecord {
    index > 0 ? chain[index - 1] : chain[index...].prefix { $0.app?.path == app.path }.last ?? chain[index]
  }
}

extension ProcessRecord {
  var sessionValue: AgentSession { AgentSession(pid: pid, started: started) }
}
