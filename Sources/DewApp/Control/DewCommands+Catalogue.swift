import AppKit
import DewCore

/// What agents learn about `dew` from the app itself: the catalogue `dew mcp` makes its tools from, and
/// the skill `dew skill install` writes. Both come from `commands`, so a command added there reaches them as it is.
extension DewCommands {
  /// Not offered to agents as MCP tools, and refused to a call through `dew mcp`: `help`, `catalogue` and `skill` describe
  /// the tools themselves (and `skill` writes into the person's agent settings); `quit` and `focus` take the browser or the
  /// screen from the person; `history` is every site's URLs, which the per-site permissions don't cover (it stays
  /// out until it has a grant of its own); `hints` is the person's Tips (what they've learned,
  /// and events as if they had done something).
  static let notAgentTools: Set<String> = ["help", "catalogue", "skill", "connect", "disconnect", "quit", "focus", "history", "reply", "hints"]

  /// First words a call through `dew mcp` can't start with: changes only a person should make (what Dew does, how its keys
  /// work, a workspace gone with its pages), and acting in Dew's own UI, where Settings and every button are. Archiving a
  /// workspace stays: it comes back. Reading the UI's state stays.
  static let personOnlyVerbs: [String: [String]] = [
    "settings": ["set"], "shortcuts": ["set", "add", "remove", "reset"], "workspaces": ["delete"], "setup": ["apply", "undo"],
    "ui": ["click", "press", "pick", "type", "key"], "dialog": ["button"],
    "buttons": ["add", "hide", "remove", "show", "move", "reset"],
  ]

  /// Set for the whole of a request that came through `dew mcp`, so what runs other commands (`run`, `press`, a batch's
  /// steps) is held to the same.
  @TaskLocal static var forAgentTool = false

  /// What a call through `dew mcp` may not do (`DewRequest.agentToolClient`). Held here, in the app, and not only by the
  /// tool: the tool's own check sees the first word, and a `run`, a `press` or a batch's step would get past it. A shell
  /// isn't held to it: a person and an agent at a terminal look the same, and the skill asks agents to leave these alone.
  func refuseForAgentTool(_ name: String, _ args: DewArguments) throws {
    if Self.notAgentTools.contains(name) { throw Failure("an agent can't use dew \(name) through dew mcp; ask the person") }
    // Your buttons are the person's to change; Dew Agent changes them once they allow it on its card.
    if let verb = args.positionals.first?.lowercased(), Self.personOnlyVerbs[name]?.contains(verb) == true,
       !(name == "buttons" && Self.buttonsAllowedOnCard) {
      throw Failure("only the person can use dew \(name) \(verb): ask them to, in Dew or a terminal")
    }
    // Dew's own UI is the person's: reading its state and scrolling, nothing else (`DewAgentPolicy.uiVerbs`).
    if name == "ui", let verb = args.positionals.first?.lowercased(), !DewAgentPolicy.uiVerbs.contains(verb) {
      throw Failure("only the person can use dew ui \(verb): ask them to, in Dew")
    }
    // Pasting reads the person's clipboard into the page (`press` sends keys Dew doesn't use to the page too).
    if name == "key" || name == "press", let text = args.rest(from: 0),
       text.split(separator: " ").compactMap({ DewKeys.parse(String($0)) }).contains(where: DewAgentPolicy.isPaste) {
      throw Failure("an agent can't paste the person's clipboard into a page: type the text instead")
    }
    // Pictures from an agent go to Dew's own folder, and other output comes back in the call: a path could be any file
    // of the person's.
    if Self.imageCommands.contains(name), !args.positionals.isEmpty || args[option: "output"] != nil {
      throw Failure("through dew mcp a screenshot goes to Dew's own folder: leave out the file")
    }
    if args[option: "output"] != nil { throw Failure("through dew mcp the output comes back in the answer: leave out -o") }
    // Logs with their cookie and sign-in header values are the person's (`console`, `network`).
  }

  /// `run` and `press` through `dew mcp`: one of the person's commands is refused (`DewAgentPolicy`).
  /// A command of an AI feature Settings › AI has off (Ask Dew, Summarize…) isn't run: it would only show the person a
  /// toast, and `dew` would say it ran. Exit 16, for the person's `dew` and an agent's alike.
  func refuseIfAIOff(_ id: CommandID) throws {
    guard let ai = try env.backend?.ai else { return }
    for feature in AIFeature.features(of: id) {
      if let refusal = ai.refusal(feature) { throw Failure(refusal.errorDescription ?? "AI is off in Settings › AI.", code: 16) }
    }
  }

  func refuseForAgentTool(_ id: CommandID, title: String) throws {
    guard Self.forAgentTool, DewAgentPolicy.isPersonOnly(id) else { return }
    throw Failure("only the person can run \(title) (\(id.rawValue)): ask them to, in Dew")
  }

  /// `dialog` through `dew mcp`: an agent answers a page's own alert, confirm or prompt, and can turn down anything; what
  /// grants something (the camera or microphone, a site permission, past a certificate error, another app) or answers
  /// Dew's own question is the person's.
  func refuseAnswerForAgentTool(_ verb: String?, _ question: ModalPresenter.Modal) throws {
    guard Self.forAgentTool, let verb, ["accept", "allow", "ok", "yes", "button"].contains(verb) else { return }
    if verb != "button", case .jsDialog = question { return }
    throw Failure("only the person can answer this (\(Self.questionName(question))): ask them to, in Dew, or dew dialog dismiss turns it down")
  }

  /// Change nothing (MCP's `readOnlyHint`). A screenshot only writes its own file. Not `tab`: it renames and moves pages.
  static let readOnlyCommands: Set<String> = ["version", "status", "windows", "tabs", "wait", "commands", "history", "text", "html",
                                              "elements", "screenshot", "snapshot"]

  /// What `dew`'s exit statuses mean, for agents (`dew mcp`'s errors, the skill). A command that exits with a new one says
  /// what it means here.
  static let exitStatuses: [Int32: String] = [
    1: "failed (the message says why)", 2: "bad usage (`dew <command> --help`)", 3: "Dew isn't running or didn't start",
    4: "AI agents are off in Dew: the person didn't allow them when Dew asked (don't retry; ask them in your chat), or Dew is closed (`dew launch` opens it, then try again)",
    5: "Dew is signed out or still in its setup: the person finishes that in Dew", 6: "a wait timed out (the page was still loading, or a page's tool didn't answer)",
    7: "the person didn't allow this agent on this site: don't retry, ask them in your chat",
    8: "the person hasn't answered Dew's question yet: ask them to answer it in Dew, then try again",
    10: "the person stopped this agent in Dew: don't retry, ask them in your chat; they resume it from Dew's menu bar item",
    11: "the person answered `ask-human` with Can't, or didn't allow what `dialog ask` put to them: ask them in your chat what to do instead",
    12: "a question to the person is open in Dew (`ask-human`): wait for its answer before acting on that page",
    13: "nothing new was picked (`picked --wait` waits for the person to pick something)",
    14: "the person ended picking without sending anything: ask them in your chat what they meant",
    15: "only the person can allow a page's permission (the camera, notifications…): `dialog ask` puts it to them, `dialog deny` turns it down",
    16: "that command uses Dew's own AI, which is off in Settings › AI: only the person turns it on; don't retry",
    17: "that `ui click` would open a menu Dew can't read the items of, which takes the person's keyboard while Dew is in the background, so nothing was clicked (or a menu opened and Dew closed it): run what it leads to with `dew run` / `dew press` (`dew commands` lists them), or ask the person in your chat. A menu Dew can read comes back as its items instead, exit 0, and `ui pick` picks one",
    18: "that would open a Dew popover or Quick Search while Dew is behind the person's app, which takes their keyboard, so nothing opened: ask the person in your chat to bring Dew forward (or to do it themselves), then try again. With Dew in front it opens as usual",
  ]

  /// Options a tool doesn't offer: a call has to end with its answer, and `--follow` streams until it's stopped (the skill
  /// still lists it for a shell, where Ctrl-C stops it); `--output`
  /// names a file (the answer comes back in the call). The last two are refused for an agent's call too.
  static let notToolOptions: Set<String> = ["follow", "output"]

  /// Answer with a picture: `--json` names its file.
  static let imageCommands: Set<String> = ["screenshot"]

  static func catalogue() -> DewCatalogue {
    let commands = Self.commands.map { command in
      DewCommandInfo(name: command.name, usage: command.usage, summary: command.summary,
                     options: DewCatalogue.options(inUsage: command.usage, valueOptions: DewArguments.valueOptions,
                                                   switchOptions: DewArguments.switchOptions).filter { !notToolOptions.contains($0.name) },
                     takesArguments: DewCatalogue.takesArguments(usage: command.usage), isTool: !notAgentTools.contains(command.name),
                     personOnly: personOnlyVerbs[command.name] ?? [], readOnly: readOnlyCommands.contains(command.name),
                     image: imageCommands.contains(command.name), ownBudget: commandsWithOwnBudget.contains(command.name))
    }
    return DewCatalogue(version: AppVersion.diagnostic(), commands: commands, instructions: AppExtras.commandLine?.mcpInstructions(commands) ?? "",
                        exitStatuses: Dictionary(uniqueKeysWithValues: exitStatuses.map { (String($0.key), $0.value) }))
  }

  /// Saves the catalogue in the profile (`DewWire.catalogueFileName`), so `dew mcp` lists this Dew's tools while it's closed
  /// without starting it. At each launch: an update changes it. Only in a build with `dew mcp` (`CommandLineExtras`).
  static func saveCatalogue(in profile: URL) {
    guard AppExtras.commandLine != nil else { return }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    guard let data = try? encoder.encode(catalogue()) else { return }
    let file = profile.appendingPathComponent(DewWire.catalogueFileName)
    Task.detached(priority: .utility) { try? data.write(to: file, options: .atomic) }
  }

  /// `dew catalogue`: always JSON, for `dew mcp`.
  func catalogueOutput() throws -> Output {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(Self.catalogue())
    let text = String(decoding: data, as: UTF8.self)
    return Output(text, data: (try? JSONSerialization.jsonObject(with: data)) ?? text)
  }

  /// Where `dew skill install` writes for tests, instead of the home folder.
  static var skillHomeOverride: URL?

}
