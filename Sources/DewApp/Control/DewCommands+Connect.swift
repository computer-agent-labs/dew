import DewCore
import Foundation

/// `dew connect` and `dew disconnect` (`DewConnect`). In a terminal the tool asks first: it sends
/// `--dry-run`, shows the plan, and on a yes sends `--yes --expect <fingerprint>`, so what's done is what was shown.
/// Anything else that sends neither gets the plan and exit 2.
extension DewCommands {
  /// This Dew's profile, and whether it's the app's own (set at launch).
  static var profile: (url: URL, isOwn: Bool) = (DewWire.defaultProfile(bundleIdentifier: Bundle.main.bundleIdentifier), true)

  static func thisDew() -> DewConnect.Dew {
    let catalogue = catalogue()
    let app = Bundle.main.bundleURL
    return DewConnect.Dew(tool: DewInstaller.tool(inApp: app), app: app, profile: profile.isOwn ? nil : profile.url,
                          isProduction: Bundle.main.bundleIdentifier == DewWire.productionBundleIdentifier,
                          skill: DewAgentGuide.skillCopy(in: profile.url), skillText: DewAgentGuide.skill(catalogue),
                          toolCount: catalogue.commands.filter(\.isTool).count)
  }

  /// The skill's one copy, which `dew connect` links agents to: rewritten at each launch, so it's this Dew's.
  static func saveSkill() {
    let dew = thisDew()
    let machine = DewConnectModel.machine(environment: ProcessInfo.processInfo.environment.filter { DewRequest.connectVariables.contains($0.key) })
    Task.detached(priority: .utility) {
      _ = try? DewAgentGuide.install(dew.skillText, in: dew.skill, force: true)
      DewConnect.repointMovedSkills(dew: dew, on: machine)
    }
  }

  func connect(_ args: DewArguments, remove: Bool) async throws -> Output {
    var agents: [DewConnect.Agent] = []
    for name in args.positionals {
      guard let agent = DewConnect.Agent(named: name) else { throw Failure("no agent \"\(name)\": \(DewConnect.Agent.names)", code: 2) }
      if !agents.contains(agent) { agents.append(agent) }
    }
    if args.has("mcp") && args.has("no-mcp") { throw Failure("--mcp or --no-mcp, not both", code: 2) }
    let request = DewConnect.Request(agents: agents, mcp: args.has("mcp") ? true : args.has("no-mcp") ? false : nil,
                                     project: args.has("project") ? DewAgentGuide.projectRoot(from: cwd) : nil,
                                     replace: args.has("replace"), remove: remove)
    let dew = Self.thisDew()
    let machine = DewConnectModel.machine(environment: environment)
    let plan = DewConnect.plan(request, dew: dew, on: machine)
    let shown = DewConnect.text(plan, done: false, machine: machine, dew: dew)
    var data = DewConnect.data(plan, done: false)
    data["text"] = shown
    if plan.blocked { throw Failure(shown) }
    guard plan.changes else { return Output(shown, data: data) }
    if args.has("dry-run") { return Output(shown, data: data) }
    guard args.has("yes") else {
      throw Failure("\(shown)\n\nNothing changed yet: run it again with --yes, or in a terminal to be asked.", code: 2)
    }
    if let expected = args[option: "expect"], expected != plan.fingerprint {
      throw Failure("something changed since the plan was shown: run dew \(remove ? "disconnect" : "connect") again")
    }
    let result = DewConnect.apply(plan, dew: dew, on: machine)
    let text = DewConnect.text(result, done: true, machine: machine, dew: dew)
    if result.steps.contains(where: { $0.action == .failed }) { throw Failure(text) }
    var done = DewConnect.data(result, done: true)
    done["text"] = text
    return Output(text, data: done)
  }
}
