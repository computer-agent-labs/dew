import Foundation

/// Lazy Search filters.
public enum LazySearchFilter: Equatable, Hashable, Sendable {
  case history, command, ai
  case newDocs
  case commandCategory(CommandCategory)
  case omnibox(extensionID: String, name: String)
  /// Only used by the Website Data manager's profile picker.
  case dataStore(workspaceID: UUID?, name: String)

  public var hasSeparateStructure: Bool {
    if case .omnibox = self { return false }
    return true
  }

  public var description: String {
    switch self {
    case .history: return "history"
    case .command: return "command"
    case .newDocs: return "newDocs"
    case .ai: return "ai"
    case .commandCategory(let category): return category.rawValue
    case .omnibox(_, let name): return name
    case .dataStore: return "dataStore"
    }
  }

  public var name: String {
    switch self {
    case .history: return "History"
    case .command: return "Commands"
    case .newDocs: return "New"
    case .ai: return "Reword"
    case .commandCategory(let category): return category.rawValue
    case .omnibox(_, let name): return name
    case .dataStore(_, let name): return name
    }
  }

  /// Chip text.
  public var chipName: String {
    switch self {
    case .commandCategory(let category): return category == .webAppActions ? "New" : LazySearchFilter.command.name
    case .command: return LazySearchFilter.command.name
    default: return name
    }
  }

  public var icon: IconSpec? {
    switch self {
    case .history: return .symbol("clock")
    case .command: return .symbol("square.2.stack.3d")
    case .ai: return .custom("dew.sparkle.filled")
    case .dataStore: return .symbol("doc.on.doc")
    default: return nil
    }
  }

  public var placeholder: String {
    switch self {
    case .ai: return "Start typing…"
    case .history: return "Search history"
    default: return ""
    }
  }
}

/// ⌥ Replace / ⇧ Split Screen (⌘ is a row's secondary action, `LazySearchSecondaryAction`).
public struct LazySearchModifiers: OptionSet, Hashable, Sendable {
  public let rawValue: Int
  public init(rawValue: Int) { self.rawValue = rawValue }

  public static let here = LazySearchModifiers(rawValue: 1 << 1)
  public static let side = LazySearchModifiers(rawValue: 1 << 2)

  /// Modifiers offered by the command bar.
  public static let all: LazySearchModifiers = [.here, .side]
  public static let allCases: [LazySearchModifiers] = [.here, .side]

  public var correspondingFlag: ShortcutModifiers {
    switch self {
    case .here: return .option
    case .side: return .shift
    default: return []
    }
  }

  public var text: String {
    switch self {
    case .here: return "Replace current page"
    case .side: return "in Split Screen"
    default: return ""
    }
  }

  public var shortText: String {
    switch self {
    case .here: return "Replace"
    case .side: return "Split Screen"
    default: return ""
    }
  }

  public var symbol: String {
    switch self {
    case .here: return "⌥"
    case .side: return "⇧"
    default: return ""
    }
  }

  public var modifierName: String {
    switch self {
    case .here: return "here"
    case .side: return "side"
    default: return ""
    }
  }

  /// Modifiers for the currently pressed keyboard modifiers.
  public static func pressed(_ flags: ShortcutModifiers) -> LazySearchModifiers {
    LazySearchModifiers(allCases.filter { flags.contains($0.correspondingFlag) })
  }

  var generators: [LazySearchModifiers] { Self.allCases.filter { contains($0) } }

  /// Action text on the highlighted row: the option's verb, unless two modifiers are active
  /// ("Replace current page in Split Screen").
  public func actionDescription(actionVerb: String? = nil) -> String {
    guard !isEmpty else { return actionVerb ?? "Go" }
    let array = generators
    guard array.count > 1 else { return actionVerb ?? array[0].text }
    return array
      .map { $0 == .side ? $0.text : $0.text.lowercased() }
      .joined(separator: " ")
      .capitalizingFirstLetter()
  }

  public func toggling(_ modifier: LazySearchModifiers, on: Bool) -> LazySearchModifiers {
    on ? union(modifier) : subtracting(modifier)
  }
}

/// ⌘ secondary action on a row.
public enum LazySearchSecondaryAction: String, Sendable, Hashable {
  case duplicate
}
