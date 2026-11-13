import AppKit
import DewCore

/// AppleScript's `command`: one of the command bar's commands, as `dew commands` lists them.
@MainActor
@objc(DewScriptCommandItem)
final class ScriptCommandItem: NSObject {
  nonisolated let id: String

  init(id: String) { self.id = id }

  /// The command bar's commands, in its order, without what only the person runs (`DewAgentPolicy`: settings, signing
  /// out, the clipboard, Hindsight, the person's own commands…), which `run command` refuses.
  static func all() -> [ScriptCommandItem] {
    guard let env = DewScripting.delegate?.commandSystem?.env else { return [] }
    return env.paletteCommands().filter { !DewAgentPolicy.isPersonOnly($0.id) }.map { ScriptCommandItem(id: $0.id.rawValue) }
  }

  nonisolated override var objectSpecifier: NSScriptObjectSpecifier? {
    DewScripting.specifier(key: "scriptCommands", id: id)
  }

  private var env: CommandEnvironment? { DewScripting.delegate?.commandSystem?.env }

  @objc var uniqueID: String { id }
  @objc var title: String { env?.row(CommandID(id))?.title ?? id }
  /// What a name specifier (`command "Tidy workspace"`) compares.
  @objc var name: String { title }
  @objc var shortcut: String {
    guard let env else { return "" }
    let id = CommandID(id)
    return env.shortcuts.displayShortcut(for: id)?.dewDescription ?? env.row(id)?.fixedShortcut.map(env.shortcuts.keycap)?.dewDescription ?? ""
  }
  @objc var isEnabled: Bool { env?.row(CommandID(id)).map { !$0.disabled } ?? false }
}

/// `run command "tidyWorkspace"` (an id or a title): what `dew run` runs, with the rules `dew run` has through `dew mcp`
/// (`DewCommands.runnableCommand` for the agent tool: not while it can't run, nor an AI command while AI is off, nor what
/// only the person runs). Any app the person let control Dew in macOS's Automation settings can send it, with no
/// setting in Dew, so it can't sign out, change settings or paste the clipboard into a page.
@objc(DewRunCommandScriptCommand)
final class RunCommandScriptCommand: NSScriptCommand {
  override func performDefaultImplementation() -> Any? {
    let text = (directParameter as? String) ?? ""
    // The title that ran, or why not (only strings cross out of the main actor's run).
    let outcome: (title: String?, refusal: String?) = MainActor.assumeIsolated {
      guard let commands = DewScripting.commands, let env = DewScripting.delegate?.commandSystem?.env else {
        return (nil, "Dew is still starting")
      }
      guard !text.trimmingCharacters(in: .whitespaces).isEmpty else {
        return (nil, "give run command a command's id or title (name of every command lists them)")
      }
      do {
        let id = try DewCommands.$forAgentTool.withValue(true) { try commands.runnableCommand(text) }
        // Titles change with the state ("Open split screen" / "Close split screen"): the one that ran.
        let title = env.row(id)?.title ?? id.rawValue
        env.run(id)
        return (title, nil)
      } catch let failure as DewCommands.Failure {
        return (nil, failure.message)
      } catch {
        return (nil, "\(error)")
      }
    }
    if let refusal = outcome.refusal {
      scriptErrorNumber = DewScripting.failed
      scriptErrorString = refusal
      return nil
    }
    return outcome.title
  }
}
