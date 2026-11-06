import Foundation
import Observation

/// Shortcut mappings: defaults (Modern/Traditional), per-command remaps (persisted by command id), keyboard-layout
/// conversion and the classic-shortcut traps. Old `Shortcuts` enum, minus globals.
@MainActor
@Observable
public final class ShortcutStore {
  @ObservationIgnored public let settings: CommandSettingsStore
  /// Remappable command ids in registry order (commands with a persisted id and a command-bar row).
  @ObservationIgnored public let remappableOrder: [CommandID]
  @ObservationIgnored public let remappableIDs: Set<CommandID>

  /// Default mapping with remaps applied; remapped commands are removed and re-appended (they move to the end).
  public private(set) var standardMapping: ShortcutMapping = ShortcutMapping()
  /// Standard mapping converted through the keyboard-layout table, plus the classic traps. What the dispatcher uses.
  public private(set) var appMapping: ShortcutMapping = ShortcutMapping()
  /// Layout table in effect (`nil` → physical US/ABC positions are matched).
  public private(set) var layoutTable: KeyboardLayoutTable?
  public private(set) var layoutID: String?
  @ObservationIgnored public var customLayoutTables: [KeyboardLayoutTable] = []
  /// Whether the active layout types a character without ⇧ / ⌥ (`KeyTranslating.types`; set by the app).
  @ObservationIgnored public var layoutTypes: @MainActor (Character) -> Bool = { USKeyLayout.typed.contains($0) }
  /// The label of the key macOS gives a ⌘ shortcut whose character no key prints (`KeyTranslating.commandKeyCode`).
  @ObservationIgnored public var layoutCommandKey: @MainActor (Character, ShortcutModifiers) -> Character? = { _, _ in nil }
  /// The label of the number-row key that is `digit` under ⌘ (AZERTY's & key for 1).
  @ObservationIgnored public var layoutNumberRowLabel: @MainActor (Character) -> Character? = { _ in nil }
  /// Called after every rebuild (layout, mapping or remap change): the app asks macOS for its keys then
  /// (`SystemKeyTranslator.prepareCommandKeys`), before menus and labels read them.
  @ObservationIgnored public var didRebuild: (@MainActor () -> Void)?

  /// Bumped on every mapping change (menus rebuild their key equivalents).
  public private(set) var revision = 0

  public init(settings: CommandSettingsStore, remappableOrder: [CommandID], layoutID: String? = nil) {
    self.settings = settings
    self.remappableOrder = remappableOrder
    self.remappableIDs = Set(remappableOrder)
    self.layoutID = layoutID
    rebuild()
  }

  public var mappingMode: ShortcutMappingMode { settings.settings.shortcutMappingMode }

  public var defaultStandardMapping: ShortcutMapping { DefaultShortcuts.defaults(for: mappingMode) }

  // MARK: Queries

  public func shortcuts(for id: CommandID) -> [Shortcut] { standardMapping[id] ?? [] }

  /// Single-key shortcuts are disabled when "Allow single key shortcuts" is off.
  public func isDisabled(_ shortcut: Shortcut) -> Bool {
    !settings.settings.enableSingleKeyShortcuts && shortcut.isSingleKey
  }

  /// The shortcut shown in tooltips, rows and menus: first non-disabled one, as its key is on the active layout
  /// (`keycap`).
  public func displayShortcut(for id: CommandID) -> Shortcut? {
    shortcuts(for: id).first { !isDisabled($0) }.map(keycap)
  }

  /// A shortcut as the person presses it on the active layout: the one label function for keycaps, tooltips and menus.
  /// Moved by the layout table (German ⌥[ is ⌥5); a ⌘ shortcut whose character no key prints on the key macOS gives
  /// it (French ⌘[ is ⌘^, German ⌘Ö); ⌘ + a digit on the number-row key that is it (AZERTY ⌘1 is ⌘&, as macOS's
  /// menus show it); ⌘= as ⌘+ where the layout has a "+" key and macOS gives "=" none (German, Nordic: Zoom In).
  /// Letters and other characters show as they are.
  public func keycap(_ shortcut: Shortcut) -> Shortcut {
    guard !shortcut.isFake else { return shortcut }
    let converted = layoutTable?.convert(shortcut) ?? shortcut
    if converted.modifiers.intersection(.flagsThatMatter) == .command, converted.key.character.isNumber,
       let key = layoutNumberRowLabel(converted.key.character), !key.isNumber {
      return Shortcut(ShortcutKey(key), converted.modifiers, layerBehind: converted.layerBehind, reserved: converted.reserved)
    }
    if converted.modifiers.contains(.command), let key = layoutCommandKey(converted.key.character, converted.modifiers) {
      return Shortcut(ShortcutKey(key), converted.modifiers, layerBehind: converted.layerBehind, reserved: converted.reserved)
    }
    if converted.key.character == "=", !layoutTypes("="), layoutTypes("+") {
      return Shortcut(ShortcutKey("+"), converted.modifiers, layerBehind: converted.layerBehind, reserved: converted.reserved)
    }
    return converted
  }

  /// A shortcut converted through the layout table, as the dispatcher's mapping has it.
  public func onLayout(_ shortcut: Shortcut) -> Shortcut { layoutTable?.convert(shortcut) ?? shortcut }

  public func isDefault(_ id: CommandID) -> Bool {
    (defaultStandardMapping[id] ?? []) == (standardMapping[id] ?? [])
  }

  public var isDefaultMapping: Bool { standardMapping == defaultStandardMapping }

  public var remappedCount: Int { remappableOrder.filter { settings.settings.remappedCommands[$0.rawValue] != nil }.count }

  /// The system-wide hot key searching from any app (`DefaultShortcuts.systemWide`), unless turned off in Preferences ›
  /// Shortcuts.
  public var searchFromAnyAppShortcut: Shortcut? {
    guard settings.settings.searchFromAnyApp else { return nil }
    return shortcuts(for: .searchFromAnyApp).first
  }

  /// Shortcuts appearing more than once across the standard mapping (each occurrence listed). The system-wide ones only
  /// work outside Dew: they conflict with nothing in it.
  public var conflictingShortcuts: [Shortcut] {
    let all = standardMapping.entries.filter { !DefaultShortcuts.systemWide.contains($0.id) }.flatMap(\.shortcuts)
    var seen = Set<Shortcut>()
    var conflicting = Set<Shortcut>()
    for shortcut in all where !seen.insert(shortcut).inserted { conflicting.insert(shortcut) }
    return all.filter { conflicting.contains($0) }
  }

  /// Commands whose shortcuts conflict with another command's.
  public var conflictingCommandIDs: Set<CommandID> {
    let conflicting = Set(conflictingShortcuts)
    return Set(standardMapping.entries.filter { !DefaultShortcuts.systemWide.contains($0.id) && $0.shortcuts.contains { conflicting.contains($0) } }
      .map(\.id))
  }

  /// Popup-modal mapping: 4 commands borrowing other commands' shortcuts, + a Peek's own keys (`peekShortcuts`) that no
  /// borrowed one takes.
  public var popupMapping: ShortcutMapping {
    var mapping = ShortcutMapping()
    for (popupCommand, source) in DefaultShortcuts.popupBorrowing {
      if let shortcuts = standardMapping[source] { mapping.set(shortcuts, for: popupCommand) }
    }
    for peek in DefaultShortcuts.peekShortcuts where mappingMode == .traditional || !peek.traditionalOnly {
      guard !mapping.entries.contains(where: { $0.shortcuts.contains(peek.shortcut) }) else { continue }
      mapping.append(peek.shortcut, for: peek.command)
    }
    return mapping
  }

  /// Pop-out mini-window mapping: the mini-window commands of the app mapping (remaps applied and converted through the
  /// keyboard layout like in the main window; the classic traps aren't among them).
  public var miniWindowMapping: ShortcutMapping {
    appMapping.filter { DefaultShortcuts.miniWindowCommands.contains($0.id) }
  }

  public func mapping(for state: ShortcutMappingState) -> ShortcutMapping {
    switch state {
    case .app: return appMapping
    case .popup: return popupMapping
    case .popout: return miniWindowMapping
    }
  }

  /// The Modern-mode classic alias entry matching a shortcut (for the "Next time, try the Dew way!" nudge).
  public func modernClassicAlias(for shortcut: Shortcut) -> ClassicShortcut? {
    guard mappingMode == .modern else { return nil }
    return DefaultShortcuts.classic.first { $0.shortcut == shortcut && $0.availableInModernMapping }
  }

  // MARK: Remapping

  /// Replace `oldShortcut` (or append when nil / not found) — recording a shortcut in the remap UI.
  public func update(_ shortcut: Shortcut, replacing oldShortcut: Shortcut?, for id: CommandID) {
    guard remappableIDs.contains(id) else { return }
    var shortcuts = standardMapping[id] ?? []
    if let oldShortcut, let index = shortcuts.firstIndex(of: oldShortcut) {
      shortcuts[index] = shortcut
    } else {
      shortcuts.append(shortcut)
    }
    persistRemap(shortcuts, for: id)
  }

  /// Replace all shortcuts of a command.
  public func setShortcuts(_ shortcuts: [Shortcut], for id: CommandID) {
    guard remappableIDs.contains(id) else { return }
    persistRemap(shortcuts, for: id)
  }

  public func clear(_ shortcut: Shortcut, for id: CommandID) {
    guard remappableIDs.contains(id), var shortcuts = standardMapping[id], let index = shortcuts.firstIndex(of: shortcut) else { return }
    shortcuts.remove(at: index)
    persistRemap(shortcuts, for: id)
  }

  public func resetToDefault(_ id: CommandID) {
    settings.settings.remappedCommands.removeValue(forKey: id.rawValue)
    rebuild()
  }

  public func resetAll() {
    settings.settings.remappedCommands = [:]
    rebuild()
  }

  private func persistRemap(_ shortcuts: [Shortcut], for id: CommandID) {
    settings.settings.remappedCommands[id.rawValue] = shortcuts
    rebuild()
  }

  // MARK: Layout

  /// Call when the keyboard input source changes.
  public func setKeyboardLayout(_ layoutID: String?) {
    guard layoutID != self.layoutID else { return }
    self.layoutID = layoutID
    rebuild()
  }

  // MARK: Build

  /// Recompute standard + app mappings (after pref/remap/layout changes).
  public func rebuild() {
    var mapping = defaultStandardMapping
    // Remaps in registry order: remove and re-append (moves remapped commands to the end of the priority order).
    let remaps = settings.settings.remappedCommands
    for id in remappableOrder {
      guard let shortcuts = remaps[id.rawValue] else { continue }
      // Remaps aren't saved with dispatch flags, and one recorded in the other mapping holds that mapping's: a default
      // shortcut the remap keeps gets this mapping's flags (Chrome's order in Traditional, Modern's layer-behind
      // aliases), any other shortcut none.
      let defaults = mapping[id] ?? []
      mapping.remove(id)
      mapping.set(shortcuts.map { shortcut in defaults.first { $0 == shortcut } ?? Shortcut(shortcut.key, shortcut.modifiers) }, for: id)
    }
    // Defaults added after people had remapped (`DefaultShortcuts.givingWayToRemaps`: `b` and ⌘S for Save page) give way
    // to a key the person added to another command: a new Dew never takes a key they already use. Only keys they added,
    // not the defaults a remap keeps; and only these commands' defaults, so any other clash still shows as a conflict to
    // resolve (`conflictingShortcuts`).
    var added = Set<Shortcut>()
    let builtIn = defaultStandardMapping
    for (raw, shortcuts) in remaps where !DefaultShortcuts.givingWayToRemaps.contains(CommandID(raw)) {
      // Only commands this Dew has: a remap synced from a newer Dew, or kept for a command since removed, binds nothing
      // here and so takes no key either.
      let id = CommandID(raw)
      guard remappableIDs.contains(id) else { continue }
      let own = builtIn[id] ?? []
      for shortcut in shortcuts where !own.contains(shortcut) { added.insert(Shortcut(shortcut.key, shortcut.modifiers)) }
    }
    if !added.isEmpty {
      for id in DefaultShortcuts.givingWayToRemaps where remaps[id.rawValue] == nil {
        guard let shortcuts = mapping[id] else { continue }
        let kept = shortcuts.filter { !added.contains($0) }
        if kept.count != shortcuts.count { mapping.set(kept, for: id) }
      }
    }
    standardMapping = DefaultShortcuts.yieldingLast(mapping)
    layoutTable = KeyboardLayouts.table(forLayoutID: layoutID, custom: customLayoutTables)

    // System-wide hot keys aren't matched inside Dew.
    var app = standardMapping.filter { !DefaultShortcuts.systemWide.contains($0.id) }
    if let table = layoutTable {
      app = app.mapShortcuts { table.convert($0) }
    }
    for classic in DefaultShortcuts.classic {
      app.add(ShortcutMapping.Entry(id: classic.trapID, shortcuts: [classic.shortcut], classicTrap: classic))
    }
    appMapping = app
    revision += 1
    didRebuild?()
  }
}
