import Foundation

/// `dew batch --tab <page>`: the page every step acts on unless the step names its own. Without it, each step would act on
/// whatever page is in front when it runs, which a step that opens or switches pages changes under the next one.
public enum DewBatchPage {
  /// What a step names instead of a page: a page (`--tab`, `-t`, `--tab=`), a workspace (`run --workspace`), a window
  /// (`screenshot --window`), or Dew's own controls (`point --ui`).
  static let ownTargetOptions = ["tab", "workspace", "window"]
  static let ownTargetSwitches = ["ui"]
  /// Commands whose `--tab` isn't simply "act on this page": `run` takes one only for the commands that act on a page.
  static let notForwarded: Set<String> = ["run"]

  /// Commands whose `--tab` applies only when no positional page/subcommand was given (`close`, `tab`).
  public static let barePageCommands: Set<String> = ["close", "tab"]

  /// Page names that refer to whichever page is currently in front (`DewCommands.tab`).
  private static let frontAliases: Set<String> = ["active", "current", "focused"]

  /// `argv` (a step, its command first) with `--tab <page>` put in after the command when the command takes `--tab`
  /// (`takesTab`, from its usage) and the step names no target of its own. A window screenshot stays one: only a page's
  /// (`screenshot --page`) is given the page. `close` and `tab` get `--tab` only when given no positional target. A step
  /// that doesn't parse is left as it is, so its own error is the one that's said.
  public static func step(_ argv: [String], page: String, command: String, takesTab: Bool) -> [String] {
    guard argv.count >= 1, takesTab, !notForwarded.contains(command),
          let args = try? DewArguments(parsing: Array(argv.dropFirst())) else { return argv }
    if ownTargetOptions.contains(where: { args[option: $0] != nil }) || ownTargetSwitches.contains(where: args.has) { return argv }
    if barePageCommands.contains(command), !args.positionals.isEmpty { return argv }
    if command == "screenshot", !args.has("page") { return argv }
    var forwarded = argv
    forwarded.insert(contentsOf: ["--tab", page], at: 1)
    return forwarded
  }

  /// What page a finished batch observes (`Page after (batch):`), or `.skip` if that page was closed later in the batch.
  public enum Observation: Equatable, Sendable {
    case page(String?)
    case skip
  }

  /// Which page a finished batch observes (`Page after (batch):`): the last page-changing step's page, falling back
  /// to the batch's own `--tab` when that step named none (so `batch --tab A` ending in `sleep` or a read on another
  /// page still looks at `A`, not whatever is in front). `open` uses the new page's returned id (`openedTabs[index]`,
  /// so `open --background` observes the page it opened) and `go` uses its positional target; neither falls back to
  /// `batchPage`. A target closed by a later `close` step skips observation.
  public static func observation(_ steps: [[String]], batchPage: String?, changing: Set<String>,
                                 aliases: [String: String], openedTabs: [Int: String] = [:]) -> Observation {
    var closed: Set<String> = []
    var closedFront = false
    for (index, step) in steps.enumerated().reversed() {
      guard let raw = step.first?.lowercased() else { continue }
      let command = aliases[raw] ?? raw
      let args = try? DewArguments(parsing: Array(step.dropFirst()))
      if command == "close" {
        if let positionals = args?.positionals, !positionals.isEmpty {
          for target in positionals {
            if Self.frontAliases.contains(target.lowercased()) { closedFront = true } else { closed.insert(target) }
          }
        } else if let target = args?[option: "tab"] {
          if Self.frontAliases.contains(target.lowercased()) { closedFront = true } else { closed.insert(target) }
        } else {
          closedFront = true
        }
        continue
      }
      guard changing.contains(command) else { continue }
      let target: String? = switch command {
      case "open": openedTabs[index]
      case "go": args?.positionals.first
      default: args?[option: "tab"] ?? batchPage
      }
      let bringsToFront = (command == "open" && args?.has("background") != true) || command == "go"
      if let target {
        let isFrontTarget = Self.frontAliases.contains(target.lowercased())
        if closed.contains(target) || (closedFront && (bringsToFront || isFrontTarget)) { return .skip }
        return .page(target)
      }
      return closedFront ? .skip : .page(nil)
    }
    if let batchPage { return closed.contains(batchPage) ? .skip : .page(batchPage) }
    return closedFront ? .skip : .page(nil)
  }
}
