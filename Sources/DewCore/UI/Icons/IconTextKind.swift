import Foundation

// Moved from IconGlyph.swift (no behaviour change): SwiftUI-free, so the AppKit twin shares it.

public extension IconSpec {
  /// URL of the remote image this icon shows, if any.
  var imageURL: URL? {
    switch self {
    case .favicon(let page, _): return FaviconURL.forPage(page)
    case .image(let url, _): return url
    default: return nil
    }
  }
}

/// Old `IconView` rules for a string icon, plus the design-system catalog's custom symbols by name (`DewSymbol`: the
/// incognito workspace's icon).
public enum IconTextKind: Equatable {
  case emoji(String)
  case symbol(String)
  case custom(DewSymbol)

  public static func classify(_ icon: String) -> IconTextKind {
    if isSingleEmoji(icon) { return .emoji(icon) }
    if let custom = DewSymbol(rawValue: icon) { return .custom(custom) }
    if icon.count == 1, let c = icon.first, c.isLetter || c.isNumber { return .symbol("\(icon.lowercased()).circle.fill") }
    if IconText.isSFSymbol(icon) { return .symbol(icon) }
    return .symbol("circle.dashed")
  }

  public static func isSingleEmoji(_ s: String) -> Bool {
    guard s.count == 1, let character = s.first else { return false }
    return character.unicodeScalars.contains { $0.properties.isEmojiPresentation || ($0.properties.isEmoji && $0.value > 0x238C) }
  }
}
