import AppKit
import DewCore

/// `dew buttons`: lists the buttons in the top bar, the title pill and the sidebar's
/// row, and adds, hides, shows, moves or resets them as Customize Buttons does, or sets a command's icon
/// (`CommandIcons`: every button and row for it follows) or puts Dew's back: the same synced layout
/// (`Preferences.buttonLayout`), held to its rules (`ButtonLayout.applying`), each change with a toast and its Undo (⌘Z).
/// A change is the person's: refused through `dew mcp` (`personOnlyVerbs`), except Dew Agent's after its card
/// (`buttonsAllowedOnCard`).
extension DewCommands {
  /// Set while Dew Agent makes the change the person allowed on its card: the one `dew buttons` change `dew mcp` lets through.
  @TaskLocal static var buttonsAllowedOnCard = false

  func buttons(_ args: DewArguments) throws -> Output {
    let app = try app
    let verb = args.positionals.first?.lowercased() ?? "list"
    let rest = Array(args.positionals.dropFirst())
    let layout = app.preferences.buttonLayout
    func name(_ item: ButtonLayout.Item) -> String { BarButtons.title(item, app: app) }

    if verb == "list" || verb == "ls" {
      let entries = layout.entries(title: name, showsNow: { Self.showsNow($0, app: app) })
      var lines: [String] = []
      // "Downloads (icon: arrow.down.to.line)": the person's icon for its command, when there's one.
      func shown(_ e: ButtonLayout.Entry, _ words: String) -> String {
        e.icon.map { "\(words) (icon: \(CommandIcons.describe($0)))" } ?? words
      }
      for place in ButtonLayout.Place.allCases {
        let here = entries.filter { $0.place == place }.map { shown($0, $0.state == .whenNeeded ? "\($0.title) (when needed)" : $0.title) }
        lines.append("\(place.title) (\(place.argument)): \(here.isEmpty ? "none" : here.joined(separator: ", "))")
      }
      let hidden = entries.filter { $0.state == .hidden }.map { shown($0, $0.title) }
      lines.append("Hidden: \(hidden.isEmpty ? "none" : hidden.joined(separator: ", "))")
      // Icons for commands with no button: their rows show them.
      let onBars = Set(entries.compactMap(\.item.command))
      let others = layout.icons.filter { !onBars.contains($0.key) }.map { id, icon in
        "\(name(.command(id))) (\(CommandIcons.describe(icon)))"
      }.sorted()
      if !others.isEmpty { lines.append("Other icons: \(others.joined(separator: ", "))") }
      var data: [[String: Any]] = entries.map { e in
        var row: [String: Any] = ["button": e.title, "id": e.item.isSpace ? "space" : e.item.token,
                                  "place": e.place.map { $0.argument as Any } ?? NSNull(), "state": e.state == .whenNeeded ? "when-needed" : e.state.rawValue]
        if let icon = e.icon { row["icon"] = icon.token }
        return row
      }
      for (id, icon) in layout.icons where !onBars.contains(id) {
        data.append(["button": name(.command(id)), "id": ButtonLayout.Item.command(id).token, "place": NSNull(), "state": "no-button", "icon": icon.token])
      }
      return Output(lines.joined(separator: "\n"), data: data)
    }

    func place(_ option: String) throws -> ButtonLayout.Place? {
      guard let text = args[option: option] else { return nil }
      guard let place = ButtonLayout.Place.named(text) else { throw Failure("--\(option) takes top, pill or sidebar", code: 2) }
      return place
    }
    func after() throws -> ButtonLayout.Item? { try args[option: "after"].map { try buttonItem($0) } }
    func one(_ usage: String) throws -> String {
      guard !rest.isEmpty else { throw Failure("usage: dew buttons \(usage)", code: 2) }
      return rest.joined(separator: " ")
    }
    let edit: ButtonEdit
    switch verb {
    case "add":
      let item = try buttonItem(try one("add <command> [--in top|pill|sidebar] [--after <button>]"), adding: true)
      edit = .add(item, in: try place("in"), after: try after())
    case "hide", "remove":
      edit = .hide(try buttonItem(try one("hide <button>")))
    case "show":
      let item = try buttonItem(try one("show <button> [--in top|pill|sidebar] [--after <button>]"), adding: true)
      edit = .show(item, in: try place("in"), after: try after())
    case "move":
      let item = try buttonItem(try one("move <button> --in top|pill|sidebar [--after <button>]"))
      guard let into = try place("in") else { throw Failure("usage: dew buttons move <button> --in top|pill|sidebar [--after <button>]", code: 2) }
      edit = .move(item, in: into, after: try after())
    case "reset":
      edit = .reset
    case "icon":
      // `icon <button> <icon>`, or `icon <button> --icon <icon>`: an SF Symbol's name or one emoji; `default` puts back Dew's.
      let usage = "icon <button> <SF Symbol name, emoji or default>"
      var words = rest
      let typed: String
      if let option = args[option: "icon"] { typed = option } else {
        guard words.count >= 2 else { throw Failure("usage: dew buttons \(usage)", code: 2) }
        typed = words.removeLast()
      }
      guard !words.isEmpty else { throw Failure("usage: dew buttons \(usage)", code: 2) }
      let icon: CommandIcon?
      do { icon = try CommandIcons.check(typed) } catch let problem as CommandIconProblem { throw Failure(problem.message) }
      edit = .icon(try buttonItem(words.joined(separator: " ")), icon)
    case "reset-icons":
      edit = .resetIcons
    default:
      throw Failure("no dew buttons \(verb): list, add, hide, show, move, reset, icon or reset-icons", code: 2)
    }
    let result: ButtonEditResult
    do {
      result = try layout.applying(edit, title: name, counting: BarButtons.counting(app))
    } catch let problem as ButtonEditProblem {
      if !problem.refused { return Output(problem.message + " Nothing changed.", data: ["changed": false, "message": problem.message]) }
      throw Failure(problem.message)
    }
    Self.applyButtons(result.layout, summary: result.summary, app: app)
    return Output(result.summary, data: ["changed": true, "message": result.summary])
  }

  /// Whether a button on a bar is drawn now: a built-in by its rule (downloads while there are some), a command when it
  /// can run here. Back and forward (once a page has history) and reload (the pointer on the title bar) are the title
  /// pill's own: "when needed", as Customize Buttons lists them.
  static func showsNow(_ item: ButtonLayout.Item, app: AppState) -> Bool {
    switch item {
    case .builtIn(.backForward), .builtIn(.reload): return false
    case .builtIn(let b): return BarButtons.applies(b, app: app)
    case .command(let id): return BarButtons.runs(id, app: app)
    case .space, .unknown: return true
    }
  }

  /// The new layout, as Customize Buttons sets it (synced), with a toast whose Undo (⌘Z too) puts back what was there,
  /// while nothing else changed it since.
  static func applyButtons(_ layout: ButtonLayout, summary: String, app: AppState) {
    let before = app.preferences.buttonLayout
    app.preferences.buttonLayout = layout
    // Dew Agent's change, after its card: the chat's step carries the Undo, so no second one here.
    guard !buttonsAllowedOnCard else { return }
    // The top bar's buttons only.
    app.effects.registerUndo(title: summary, menuName: "Button Change", stack: false, scope: .none, undo: { [weak app] in
      guard let app, app.preferences.buttonLayout == layout else { return }
      app.preferences.buttonLayout = before
    }, cleanup: nil)
    app.effects.present(toast: ActionToast(title: summary, icon: "rectangle.3.group", showsUndo: true))
  }

  /// A button by name: a built-in ("downloads", "Side page"), "space", or a command (its id or title, as `dew run` takes
  /// it); a built-in's own command (Lazy Search, copy link…) is that built-in. `adding`: a command must be one that can be
  /// a button here (the command bar offers it, as Customize Buttons's search does).
  func buttonItem(_ text: String, adding: Bool = false) throws -> ButtonLayout.Item {
    let trimmed = text.trimmingCharacters(in: .whitespaces)
    if trimmed.lowercased() == "space" { return .newSpace }
    if let b = ButtonLayout.BuiltIn.named(trimmed) { return .builtIn(b) }
    let raw = trimmed.hasPrefix(ButtonLayout.Item.commandPrefix) ? String(trimmed.dropFirst(ButtonLayout.Item.commandPrefix.count)) : trimmed
    let id = try command(raw)
    if let b = ButtonLayout.BuiltIn.allCases.first(where: { $0.command == id }) { return .builtIn(b) }
    let item = ButtonLayout.Item.command(id)
    let placed = ButtonLayout.Place.allCases.contains { (try? app.preferences.buttonLayout.items($0).contains(item)) == true }
    if adding, !placed {
      let env = try env
      guard !id.rawValue.hasPrefix("doc."), id != .editButtons, env.row(id) != nil else {
        throw Failure("\(env.row(id)?.title ?? id.rawValue) can't be a button here: it doesn't run in this window")
      }
    }
    return item
  }
}
