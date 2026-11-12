import SwiftUI

/// A keycap. Input is a shortcut token: modifiers `shift command control option function`,
/// key names (`arrow.up`, `space`, `escape`, `return`, `tab`…) or a character.
public struct KeycapView: View {
  public enum Style: Equatable {
    case primary, secondary, plain, text
    case actionButton(ModalButton.Style)
  }

  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }

  public let token: String
  public var highlighted: Bool
  public var poppedOut: Bool
  public var size: CGFloat
  public var style: Style
  public var filled: Bool

  public init(token: String, highlighted: Bool = false, poppedOut: Bool = false, size: CGFloat = 24, style: Style = .primary,
              filled: Bool = true) {
    self.token = token
    self.highlighted = highlighted
    self.poppedOut = poppedOut
    self.size = size
    self.style = style
    self.filled = filled
  }

  /// Keycaps for a shortcut token list: ⇧/→ combos use the secondary (split-screen) style.
  public static func style(for tokens: [String]) -> Style {
    tokens.contains("shift") || tokens.contains("arrow.right") ? .secondary : .primary
  }

  private var symbol: String { Self.symbol(for: token) }

  static func symbol(for token: String) -> String {
    switch token {
    case " ": return "space"
    case "\t": return "tab"
    case "\r": return "return"
    case "\u{7F}": return "delete.left"
    case "function": return "globe"
    case ">": return "chevron.right"
    case "<": return "chevron.left"
    case "→", "\u{F703}": return "arrow.right"
    case "←", "\u{F702}": return "arrow.left"
    case "↑", "\u{F700}": return "arrow.up"
    case "↓", "\u{F701}": return "arrow.down"
    case "+": return "plus"
    case "-": return "minus"
    case "?": return "questionmark"
    case "!": return "exclamationmark"
    case "$": return "dollarsign"
    case "@": return "at"
    case "click": return "cursorarrow.rays"
    default: return token.lowercased()
    }
  }

  private enum Kind { case singleCharacter, slash, symbol, special }

  private var kind: Kind { Self.kind(of: symbol) }

  private static func kind(of symbol: String) -> Kind {
    if [";", "[", "]", ",", "space", "tab", "esc", "shift"].contains(symbol) { return .special }
    if symbol == "/" { return .slash }
    if symbol.count == 1 || symbol.allSatisfy(\.isNumber) { return .singleCharacter }
    return .symbol
  }

  /// One key of a line of `.text` keys: its letter or word, or an SF Symbol.
  public enum TextGlyph: Equatable, Sendable { case text(String), symbol(String) }

  /// A shortcut's keys as one line of `.text` keys reads them, set like a macOS menu's "⇧⌘K": the modifiers in macOS's
  /// order (`ShortcutModifiers.menuOrdered`), modifiers and arrows as symbols (⇧ for shift too), the key as its upper-case
  /// letter, a few named keys as words ("esc", "space", "tab") with a thin space before them.
  public static func textGlyphs(_ tokens: [String]) -> [TextGlyph] {
    ShortcutModifiers.menuOrdered(tokens).enumerated().map { index, token in
      let symbol = Self.symbol(for: token)
      switch symbol == "shift" ? Kind.symbol : Self.kind(of: symbol) {
      case .singleCharacter: return .text(symbol.uppercased())
      case .slash: return .text("/")
      case .symbol: return .symbol(symbol)
      case .special: return .text((index == 0 || symbol.count == 1 ? "" : "\u{2009}") + symbol)
      }
    }
  }

  /// `textGlyphs` as one run of text, a point between keys as a menu's "⌘Z" has (run together, ⌥ and ← touched). Each
  /// key in its own square cap left a cap's width of air between ⌘ and Z.
  public static func textKeys(_ tokens: [String], size: CGFloat) -> Text {
    let glyphs = textGlyphs(tokens)
    return glyphs.enumerated().reduce(Text(verbatim: "")) { line, item in
      let key: Text
      switch item.element {
      case .text(let text): key = Text(verbatim: text).font(.system(size: size * 0.72, weight: .semibold, design: .rounded))
      case .symbol(let name): key = Text(Image(systemName: name)).font(.system(size: size * 0.66, weight: .semibold, design: .rounded))
      }
      return line + (item.offset == glyphs.count - 1 ? key : key.kerning(1))
    }
  }

  private var isActionButton: Bool { if case .actionButton = style { return true }; return false }

  private var fontSize: CGFloat {
    if isActionButton { return 13 }
    switch kind {
    case .special, .symbol: return size * 0.7
    case .singleCharacter, .slash: return size * 0.75
    }
  }

  private var backgroundColor: Color {
    if poppedOut { return theme.background }
    switch style {
    case .primary: return theme.accent.highlighted(highlighted ? .mild : nil)
    case .secondary: return theme.accentAlt.highlighted(highlighted ? .mild : nil)
    // An outlined cap's glyph and outline take this colour too: secondary itself, not 70 % of it.
    case .plain: return filled ? Color.secondary.opacity(0.7) : Color.secondary
    case .text, .actionButton: return .clear
    }
  }

  private var foregroundColor: Color {
    switch style {
    case .primary, .secondary:
      if poppedOut {
        switch style {
        case .primary: return theme.accent.highlighted(highlighted ? .mild : nil)
        default: return theme.accentAlt.highlighted(highlighted ? .mild : nil)
        }
      }
      return theme.background.highlighted(highlighted ? .low : nil)
    case .text, .plain:
      return highlighted ? .primary : .secondary
    case .actionButton(let buttonStyle):
      return ActionButtonStyle.colors(for: buttonStyle, background: theme.background, accent: theme.accent).foreground.opacity(highlighted ? 1 : 0.5)
    }
  }

  public var body: some View {
    ZStack {
      if !isActionButton {
        Image(systemName: "square.fill")
          .foregroundColor(.clear)
          .font(.system(size: size, weight: .regular, design: .monospaced))
      }

      Group {
        if filled {
          RoundedRectangle(cornerRadius: 3, style: .continuous)
        } else {
          RoundedRectangle(cornerRadius: 3, style: .continuous).stroke(style: StrokeStyle(lineWidth: 1.5))
        }
      }
      .padding(.vertical, 1)
      .foregroundColor(backgroundColor)
      .frame(height: size)
      .frame(maxWidth: .infinity)
      .layoutPriority(-1)

      Group {
        switch kind {
        case .singleCharacter:
          Text(symbol.uppercased())
            .font(.system(size: fontSize, weight: .medium, design: .rounded))
            .kerning(-0.75)
        case .slash:
          Image(systemName: "minus")
            .font(.system(size: fontSize, weight: .medium, design: .rounded))
            .rotationEffect(.degrees(120))
        case .symbol:
          Image(systemName: symbol)
            .font(.system(size: fontSize, weight: .bold, design: .rounded))
        case .special:
          Text(symbol)
            .font(.system(size: fontSize, weight: .medium, design: .rounded))
            .padding(.bottom, isActionButton ? 0 : 2)
            .padding(.horizontal, isActionButton ? 0 : 5)
        }
      }
      .foregroundColor(filled ? foregroundColor : backgroundColor)
      .lineLimit(1)
      .padding(isActionButton ? 0 : 1)
    }
    .modifier(PoppedOutShadow(active: poppedOut))
    .padding(.horizontal, style == .text ? 0 : 2)
  }
}

private struct PoppedOutShadow: ViewModifier {
  let active: Bool
  func body(content: Content) -> some View {
    if active {
      content.compositingGroup()
        .shadow(color: .black.opacity(0.02), radius: 2)
        .shadow(color: .primary.opacity(0.5), radius: 1, x: 0, y: 1)
        .shadow(color: .black.opacity(0.02), radius: 2)
    } else {
      content
    }
  }
}

/// A shortcut's keys as one tight line of grey text ("⇧⌘K", as a macOS menu sets it): `.text` keys, wherever a row
/// of them shows.
public struct KeycapText: View {
  public let tokens: [String]
  public var size: CGFloat
  public var highlighted: Bool

  public init(tokens: [String], size: CGFloat = 24, highlighted: Bool = false) {
    self.tokens = tokens
    self.size = size
    self.highlighted = highlighted
  }

  public var body: some View {
    KeycapView.textKeys(tokens, size: size)
      .foregroundStyle(highlighted ? Color.primary : Color.secondary)
      .lineLimit(1)
      .fixedSize()
  }
}

/// A row of keycaps, modifiers in macOS's order (⌥⌘←); `.text` keys as one tight line (`KeycapText`).
public struct KeycapRow: View {
  public let tokens: [String]
  public var size: CGFloat
  public var style: KeycapView.Style?
  public var highlighted: Bool
  public var filled: Bool

  public init(tokens: [String], size: CGFloat = 24, style: KeycapView.Style? = nil, highlighted: Bool = false, filled: Bool = true) {
    self.tokens = tokens
    self.size = size
    self.style = style
    self.highlighted = highlighted
    self.filled = filled
  }

  public var body: some View {
    if style == .text {
      KeycapText(tokens: tokens, size: size, highlighted: highlighted)
    } else {
      HStack(spacing: 0) {
        ForEach(Array(ShortcutModifiers.menuOrdered(tokens).enumerated()), id: \.offset) { _, token in
          KeycapView(token: token, highlighted: highlighted, size: size, style: style ?? KeycapView.style(for: tokens), filled: filled)
        }
      }
    }
  }
}
