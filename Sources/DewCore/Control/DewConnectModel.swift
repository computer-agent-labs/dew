import Foundation
import Observation

/// Settings › Advanced › "Connect your AI agents": the agents found on this Mac, each with a switch, the plan for the
/// ones chosen, and Connect / Disconnect. The same `DewConnect` as `dew connect`, so a person never needs Terminal.
@MainActor
@Observable
public final class DewConnectModel {
  /// This Dew (the app's catalogue and profile), set at launch.
  public static var thisDew: (@MainActor () -> DewConnect.Dew)?
  /// A home folder for E2E runs, instead of the person's: their agents' settings are never touched by a test. With it,
  /// the shell's variables are left out and `dew` goes in its `.local/bin` unless `DewCommandInstall.directoriesOverride`
  /// says where.
  public static var homeOverride: URL?

  /// The Mac as `dew connect` sees it, `environment` being the shell's (`DewRequest.connectVariables`).
  public static func machine(environment: [String: String]) -> DewConnect.Machine {
    guard let home = homeOverride else {
      return DewConnect.Machine(home: FileManager.default.homeDirectoryForCurrentUser, environment: environment,
                                commandFolders: DewCommandInstall.directoriesOverride ?? DewInstaller.defaultDirectories())
    }
    return DewConnect.Machine(home: home, environment: [:],
                              commandFolders: DewCommandInstall.directoriesOverride ?? [home.appendingPathComponent(".local/bin", isDirectory: true)])
  }

  public private(set) var machine: DewConnect.Machine?
  /// This Dew, read once when the group opens (its catalogue and skill).
  private var dew: DewConnect.Dew?
  public private(set) var detected: [DewConnect.Agent] = []
  public var chosen: Set<DewConnect.Agent> = [] { didSet { replan() } }
  /// The MCP server for agents with a shell too (`--mcp`).
  public var mcpEverywhere = false { didSet { replan() } }
  public private(set) var plan: DewConnect.Plan?
  /// What Connect or Disconnect did, until the choice changes.
  public private(set) var result: DewConnect.Plan?
  public private(set) var isLoading = false

  public init() {}

  public var isAvailable: Bool { Self.thisDew != nil }

  /// Looks for agents, with the variables a new Terminal would have (a shell's profile may set `CODEX_HOME`).
  public func load() async {
    isLoading = true
    defer { isLoading = false }
    let variables = Self.homeOverride == nil ? await DewCommandInstall.loginShellVariables(DewRequest.connectVariables) ?? [:] : [:]
    let machine = Self.machine(environment: variables)
    dew = Self.thisDew?()
    self.machine = machine
    detected = DewConnect.detected(on: machine)
    result = nil
    chosen = Set(detected)
  }

  private func replan() {
    result = nil
    guard let machine, let dew, !chosen.isEmpty else {
      plan = nil
      canDisconnect = false
      return
    }
    plan = DewConnect.plan(request(remove: false), dew: dew, on: machine)
    canDisconnect = DewConnect.plan(request(remove: true), dew: dew, on: machine).changes
  }

  private func request(remove: Bool) -> DewConnect.Request {
    DewConnect.Request(agents: DewConnect.Agent.allCases.filter(chosen.contains), mcp: mcpEverywhere ? true : nil, remove: remove)
  }

  public func connect() { run(remove: false) }
  public func disconnect() { run(remove: true) }

  private func run(remove: Bool) {
    guard let machine, let dew, !chosen.isEmpty else { return }
    let plan = DewConnect.plan(request(remove: remove), dew: dew, on: machine)
    let done = DewConnect.apply(plan, dew: dew, on: machine)
    self.plan = DewConnect.plan(request(remove: false), dew: dew, on: machine)
    canDisconnect = DewConnect.plan(request(remove: true), dew: dew, on: machine).changes
    result = done
  }

  /// Something to disconnect among the chosen agents: worked out with the plan, not on each redraw (it reads every
  /// settings file).
  public private(set) var canDisconnect = false

  // MARK: What the rows say

  /// One agent's line: what Connect will do for it, or what was done.
  public func summary(for agent: DewConnect.Agent) -> String {
    guard let machine else { return "" }
    let source = result ?? plan
    guard chosen.contains(agent), let source else { return "Left as it is" }
    let steps = source.steps.filter { $0.agents.contains(agent) }
    guard !steps.isEmpty else { return "Nothing to do" }
    return steps.map { Self.sentence(DewConnect.phrase($0, done: result != nil, machine: machine)) }.joined(separator: " · ")
  }

  static func sentence(_ phrase: String) -> String { phrase.prefix(1).uppercased() + phrase.dropFirst() }

  /// The `dew` command's line, the PATH notes, or what failed.
  public var status: String? {
    guard let machine, let source = result ?? plan else { return nil }
    var lines = source.steps.filter { $0.kind == .command }.map { Self.sentence(DewConnect.phrase($0, done: result != nil, machine: machine)) }
    if result == nil || !source.removing { lines += source.notes }
    if source.blocked { lines.append("Nothing can change until that's fixed.") }
    return lines.joined(separator: "\n")
  }

  /// Why the MCP server isn't for everyone, under its switch.
  public var mcpNote: String {
    "Its \(dew?.toolCount ?? 30) tools load into every conversation, so by default only agents without a shell get it, like Claude Desktop. The others use Dew's skill."
  }
}
