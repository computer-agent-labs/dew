import AppKit
import DewCore

/// A page row's buttons as the person set them (`ButtonLayout.Place.pageRow`): Dew's ⋯, pin and ✓ that show, and the
/// person's own commands, in their order, read from the preferences once per window for all its rows
/// (`RowInputs.Common.pageRow`). Spaces and a newer build's tokens aren't drawn here.
///
/// The person's own show on hover with ⋯, each a `TabActionButton` with its command's icon (an outline where Dew's is a
/// filled symbol, as the sidebar's rows draw them: one style in a row), and run on the row's page
/// (`CommandEnvironment.run(_:target:)`), as the page's menu acts on it. Only commands that act on one page
/// (`PageCommands`) and can run here (their command-bar row is offered now) are drawn; checked as the row shows them,
/// on hover, not while every row reads what it shows. A narrow row, and a pair's row, lists them at the top of the page's
/// menu instead (`menuItems`).
struct PageRowLayout: Equatable {
  /// The row's buttons in order: Dew's three that show, and the person's commands.
  var items: [ButtonLayout.Item] = PageRowLayout.standardItems
  /// "double-click to rename" is hidden (`ButtonLayout.Part.renameHint`).
  var hidesRenameHint = false

  static let standardItems = ButtonLayout.standard.items(.pageRow)

  init() {}

  init(_ layout: ButtonLayout) {
    items = layout.items(.pageRow).filter { item in
      switch item {
      case .builtIn(let b): return b.defaultPlace == .pageRow
      case .command: return true
      case .space, .unknown: return false
      }
    }
    hidesRenameHint = layout.hides(.renameHint)
  }

  func shows(_ b: ButtonLayout.BuiltIn) -> Bool { items.contains(.builtIn(b)) }

  /// The person's commands, in order (not yet checked for whether they can run here).
  var commands: [CommandID] { items.compactMap { if case .command(let id) = $0 { id } else { nil } } }
}

@MainActor
enum PageRowButtons {
  /// The narrowest the title gets before the person's own buttons fold into ⋯'s menu, the last-placed first: its icon's
  /// room and about ten characters.
  static let titleRoom: CGFloat = 80

  /// Of `commands`, those a page row draws now: each acts on one page and can run here.
  static func runnable(_ commands: [CommandID], app: AppState) -> [CommandID] {
    commands.filter { PageCommands.acts($0, library: app.library) && BarButtons.runs($0, app: app) }
  }

  /// The person's own on page rows that a row draws now (`runnable`), from the window's preferences.
  static func own(app: AppState) -> [CommandID] { runnable(PageRowLayout(app.preferences.buttonLayout).commands, app: app) }

  /// A command's glyph on the row (`BarButtons.rowGlyph`).
  static func glyph(_ id: CommandID, app: AppState) -> IconSpec { BarButtons.rowGlyph(.command(id), app: app) }

  static func title(_ id: CommandID, app: AppState) -> String { BarButtons.title(.command(id), app: app) }

  /// Its tooltip: its name and its keys.
  static func toolTip(_ id: CommandID, app: AppState) -> DewToolTip {
    let env = app.commandSystem?.env
    let shortcut = env?.row(id).flatMap { env?.rowShortcutStrings(id, row: $0) } ?? []
    return DewToolTip(title(id, app: app), shortcut: shortcut)
  }

  /// Runs `id` on `page`, whatever page is in front, as the command bar runs it on a named page.
  static func run(_ id: CommandID, on page: BrowserTab, app: AppState) {
    guard app.tab(page.id) != nil else { return }
    app.commandSystem?.env.run(id, target: .page(page.id), source: .button)
  }

  /// The person's own for `page`, at the top of its menu (with a divider after them): a narrow row's that folded, or a
  /// pair's row's (none: nothing).
  static func menuItems(_ ids: [CommandID], page: BrowserTab, app: AppState) -> [DewMenuItem] {
    guard !ids.isEmpty else { return [] }
    let items: [DewMenuItem] = ids.map { id in
      let icon = glyph(id, app: app)
      var symbol: String?
      if case .symbol(let name) = icon, NSImage.symbol(named: name) != nil { symbol = name }
      return .button(title(id, app: app), systemImage: symbol) { [weak app] in
        guard let app else { return }
        run(id, on: page, app: app)
      }
    }
    return items + [.divider]
  }
}
