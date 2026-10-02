import Foundation

/// All Dew commands. `rowOrder` keeps the commands with rows in one fixed order (palette rows are grouped by category
/// but keep this order within a category); shortcut-only commands follow.
@MainActor
public final class CommandRegistry {
  public let definitions: [CommandDefinition]
  public let rowOrder: [CommandID]
  private let byID: [CommandID: CommandDefinition]

  init(rows: [CommandDefinition], shortcutOnly: [CommandDefinition]) {
    self.definitions = rows + shortcutOnly
    self.rowOrder = rows.map(\.id)
    var byID: [CommandID: CommandDefinition] = [:]
    for definition in definitions {
      precondition(byID[definition.id] == nil, "Duplicate command id \(definition.id)")
      byID[definition.id] = definition
    }
    self.byID = byID
  }

  public subscript(id: CommandID) -> CommandDefinition? { byID[id] }

  public var ids: [CommandID] { definitions.map(\.id) }

  /// Commands the remap UI lists: persisted id + a row (rows with a fixed shortcut are filtered by the UI).
  public var remappableOrder: [CommandID] {
    rowOrder.filter { byID[$0]?.persistedID == true }
  }

  public static let standard: CommandRegistry = CommandRegistry(
    rows: Commands.workspaces + Commands.pages + Commands.customization + Commands.webNavigation + Commands.lazySearch
      + Commands.navigation + Commands.splitScreen + Commands.miniWindow + Commands.applets + Commands.extensions
      + Commands.advanced + Commands.help + Commands.migration + Commands.passwords + Commands.settings + Commands.newDocs,
    shortcutOnly: Commands.shortcutOnly + Commands.goToApplets
  )
}

/// A command-bar row with its command and keycaps (palette, cheat sheet, remap UI, menus).
public struct PaletteCommand: Identifiable {
  public var id: CommandID
  public var row: CommandRow
  public var shortcutStrings: [String]
  public var immutableShortcut: Bool { row.fixedShortcut != nil }
}

public extension CommandEnvironment {
  /// Every active command row, in registry order.
  func paletteCommands() -> [PaletteCommand] {
    registry.rowOrder.compactMap { id in
      guard let row = registry[id]?.row?(self) else { return nil }
      return PaletteCommand(id: id, row: row, shortcutStrings: rowShortcutStrings(id, row: row))
    }
  }
}

/// Namespace for command definition lists.
@MainActor
enum Commands {
  // Shared row helpers.

  /// Why Lock is off in Quick.
  static let quickRefusal = BrowserActions.moveOutOfQuickFirst

  static func pageSubtitle(_ env: CommandEnvironment, secondary: Bool, selectionAware: Bool = true) -> String? {
    let ctx = env.context
    if selectionAware, ctx.isSelectMode { return "\(ctx.selectedTabIDs.count) selected pages" }
    return (secondary ? ctx.secondaryTab : ctx.primaryTab)?.commandSubtitle
  }

  static func noTarget(_ env: CommandEnvironment, secondary: Bool, selectionAware: Bool = true) -> Bool {
    let ctx = env.context
    if selectionAware, ctx.isSelectMode { return false }
    return (secondary ? ctx.secondaryTabID : ctx.primaryTabID) == nil
  }
}
