import Foundation

// What Dew Agent's Help changes for the person: settings and shortcuts, always on a card
// the person answers (never auto mode: these are floors), each change kept in a small local list so it can be undone.

/// A setting Dew Agent proposes to change: where it is, and from what to what.
public struct HelpSettingChange: Codable, Equatable, Sendable {
  public var key: String
  public var section: String
  public var title: String
  public var from: String
  public var to: String
  public init(key: String, section: String, title: String, from: String, to: String) {
    self.key = key; self.section = section; self.title = title; self.from = from; self.to = to
  }

  /// "Websites › Preview URL on hover: Off → On".
  public var line: String { "\(section) › \(title): \(Self.word(from)) → \(Self.word(to))" }

  /// A value as the card shows it: On and Off for switches, the value otherwise.
  public static func word(_ value: String) -> String {
    switch value {
    case "true": return "On"
    case "false": return "Off"
    case "": return "nothing"
    default: return value
    }
  }
}

/// One change made through Help, for undo: what it was before, and in which chat.
public struct HelpChange: Codable, Equatable, Sendable, Identifiable {
  public enum What: Codable, Equatable, Sendable {
    case setting(HelpSettingChange)
    /// A command's shortcuts before and after (`ShortcutStore`'s strings), and those of the command its keys were taken
    /// from.
    case shortcut(command: String, title: String, before: [String], after: [String], other: String?, otherBefore: [String]?)
  }
  public var id: UUID
  public var what: What
  public var at: Date
  public var chat: String
  public var undone: Bool

  public init(id: UUID = UUID(), what: What, at: Date = Date(), chat: String, undone: Bool = false) {
    self.id = id; self.what = what; self.at = at; self.chat = chat; self.undone = undone
  }

  /// "Websites › Preview URL on hover: Off → On", "Morning ☀️: opt+m": keys as `DewKeys` writes them (what Dew Agent reads).
  public var line: String { line(keys: { $0 }) }

  /// The line with each shortcut written by `keys` (the panel's: "Ask Dew: ⌘J → ⌥⌘A", as the person reads keys).
  public func line(keys: (String) -> String) -> String {
    switch what {
    case .setting(let change): return change.line
    case .shortcut(_, let title, let before, let after, _, _):
      func written(_ list: [String]) -> String { list.isEmpty ? "no shortcut" : list.map(keys).joined(separator: ", ") }
      return "\(title): \(written(before)) → \(written(after))"
    }
  }
}

/// The changes Help made, newest last: the last 100, kept with the account's settings, so "undo that" works after a
/// relaunch too.
@MainActor
public final class HelpChangeLedger {
  public static let capacity = 100
  let defaults: UserDefaults
  let key: String

  public init(defaults: UserDefaults, key: String = "dewAgent.help.changes") {
    self.defaults = defaults; self.key = key
  }

  public var changes: [HelpChange] {
    get { (defaults.data(forKey: key)).flatMap { try? JSONDecoder().decode([HelpChange].self, from: $0) } ?? [] }
    set { defaults.set(try? JSONEncoder().encode(Array(newValue.suffix(Self.capacity))), forKey: key) }
  }

  public func record(_ change: HelpChange) { changes.append(change) }

  public func markUndone(_ id: UUID) {
    var all = changes
    guard let i = all.firstIndex(where: { $0.id == id }) else { return }
    all[i].undone = true
    changes = all
  }

  public func change(_ id: UUID) -> HelpChange? { changes.first { $0.id == id } }

  /// What Dew Agent reads when asked to undo: the last changes not undone yet, newest first.
  public func recentText(limit: Int = 10) -> String {
    let open = changes.filter { !$0.undone }.suffix(limit).reversed()
    guard !open.isEmpty else { return "Help hasn't changed anything that could be undone." }
    let f = ISO8601DateFormatter()
    return open.map { "\(f.string(from: $0.at)): \($0.line)" }.joined(separator: "\n")
  }
}

/// Which keys and commands a Help shortcut card may never take, checked by Dew.
public enum HelpShortcutRules {
  /// macOS's own (switching apps, Spotlight, Force Quit, screenshots, input sources, the Dock, lock screen, Spaces) and
  /// Dew's that every Mac app answers (quit, hide, minimise).
  public static let macOSKeys: [String] = [
    "cmd+tab", "cmd+shift+tab", "cmd+`", "cmd+space", "ctrl+space", "cmd+opt+esc", "cmd+shift+3", "cmd+shift+4", "cmd+shift+5",
    "ctrl+cmd+q", "ctrl+left", "ctrl+right", "ctrl+up", "ctrl+down", "opt+cmd+d", "cmd+q", "cmd+h", "cmd+opt+h", "cmd+m",
  ]
  /// Text editing's own, everywhere: copy, paste, cut, select all, undo, redo.
  public static let editingKeys: [String] = ["cmd+c", "cmd+v", "cmd+x", "cmd+a", "cmd+z", "cmd+shift+z"]
  /// Keys pages and fields need on their own, even when single-key shortcuts are on: editing and moving the cursor.
  public static let bareKeys: [String] = ["escape", "return", "tab", "space", "delete", "forwarddelete",
                                          "up", "down", "left", "right", "home", "end", "pageup", "pagedown"]

  static let macOS = Set(macOSKeys.compactMap(DewKeys.parse))
  static let editing = Set(editingKeys.compactMap(DewKeys.parse))
  static let bare = Set(bareKeys.compactMap(DewKeys.parse))

  /// Why `shortcut` can't be used, or nil. `glyphs` writes it as the person reads it.
  public static func problem(_ shortcut: Shortcut, glyphs: String, singleKeysOff: Bool) -> String? {
    let plain = Shortcut(shortcut.key, shortcut.modifiers)
    if macOS.contains(plain) { return "\(glyphs) belongs to macOS." }
    if editing.contains(plain) { return "\(glyphs) is for copying, pasting and undoing text everywhere." }
    if bare.contains(plain) { return "\(glyphs) on its own is for pages and text fields." }
    if shortcut.modifiers.contains(.function) { return "\(glyphs): fn and Globe shortcuts are macOS's." }
    if shortcut.modifiers.isEmpty, isFunctionKey(shortcut.key) { return "\(glyphs) on its own is macOS's (brightness, sound, Mission Control…)." }
    if shortcut.modifiers.isEmpty, singleKeysOff { return "Single-key shortcuts are off (Settings › Shortcuts)." }
    return nil
  }

  /// F1–F35 (AppKit's function-key characters, U+F704…U+F726).
  static func isFunctionKey(_ key: ShortcutKey) -> Bool {
    guard let scalar = key.character.unicodeScalars.first?.value else { return false }
    return (0xF704...0xF726).contains(scalar)
  }

  /// Commands only the person runs (deleting, clearing, logging out: `DewAgentPolicy.isPersonOnly`) get no shortcut
  /// from Dew Agent: a key that does one is the person's to choose in Settings.
  public static func commandAllowed(_ id: CommandID) -> Bool { !DewAgentPolicy.isPersonOnly(id) }
}
