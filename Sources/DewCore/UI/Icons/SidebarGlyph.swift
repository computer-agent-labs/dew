import AppKit

// Moved from WorkspaceIconGlyph.swift (no behaviour change): SwiftUI-free, so the AppKit twin (docs/app-ui.md) shares it.

/// Resolves an icon string: a single emoji renders as text, a single letter/digit becomes
/// `<x>.circle.fill`, a valid SF Symbol name renders as the symbol, anything else falls back to `circle.dashed`. A custom
/// symbol of the design-system catalog (`DewSymbol`: the incognito workspace's hat and glasses) renders as that symbol.
public enum SidebarGlyph: Equatable {
  case emoji(String)
  case symbol(String)
  case custom(DewSymbol)

  public static func resolve(_ icon: String) -> SidebarGlyph {
    if icon.isSingleEmoji { return .emoji(icon) }
    if let custom = DewSymbol(rawValue: icon) { return .custom(custom) }
    if icon.count == 1, let c = icon.first, c.isLetter || c.isNumber { return .symbol("\(c.lowercased()).circle.fill") }
    if !icon.isEmpty, NSImage(systemSymbolName: icon, accessibilityDescription: nil) != nil { return .symbol(icon) }
    return .symbol("circle.dashed")
  }

  public var isSymbol: Bool {
    switch self {
    case .symbol, .custom: return true
    case .emoji: return false
    }
  }
}
