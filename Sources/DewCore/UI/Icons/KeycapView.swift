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

  /// The shared key table (`KeyGlyph`): "arrow.right" draws a right arrow, never the name.
  static func symbol(for token: String) -> String { KeyGlyph.symbol(for: token) }

  private enum Kind { case singleCharacter, slash, symbol, special }

  private var kind: Kind { Self.kind(of: symbol) }

  private static func kind(of symbol: String) -> Kind {
    if [";", "[", "]", ","].contains(symbol) || KeyGlyph.words.contains(symbol) { return .special }
    if symbol == "/" { return .slash }
    if KeyGlyph.symbolNames.contains(symbol) { return .symbol }
    if symbol.count == 1 || symbol.allSatisfy(\.isNumber) { return .singleCharacter }
    // A key no table knows is written as itself, not an SF Symbol that doesn't exist (an empty cap).
    return .special
  }

  /// One key of a line of `.text` keys: a character or word, or an SF Symbol for a key with no character (a click).
  public enum TextGlyph: Equatable, Sendable { case text(String), symbol(String) }

  /// The character a macOS menu writes for a key whose cap draws an SF Symbol.
  static let menuCharacters: [String: String] = [
    "command": "⌘", "option": "⌥", "control": "⌃", "shift": "⇧", "globe": "fn",
    "arrow.left": "←", "arrow.right": "→", "arrow.up": "↑", "arrow.down": "↓", "delete.left": "⌫", "delete.right": "⌦",
    "return": "↩",
    "plus": "+", "minus": "-", "questionmark": "?", "exclamationmark": "!", "dollarsign": "$", "at": "@",
  ]

  /// Keys written as a word, set off from their neighbours by a thin space.
  static let menuWords: [String: String] = ["space": "space", "tab": "tab", "esc": "esc", "escape": "esc"]

  /// What VoiceOver says for a key ("option E", not "⌥ E").
  static let spokenNames: [String: String] = [
    "command": "command", "option": "option", "control": "control", "shift": "shift", "globe": "function",
    "arrow.left": "left arrow", "arrow.right": "right arrow", "arrow.up": "up arrow", "arrow.down": "down arrow",
    "delete.left": "delete", "delete.right": "forward delete", "arrow.up.to.line": "page up",
    "arrow.down.to.line": "page down", "arrow.up.left": "home", "arrow.down.right": "end", "clear": "clear", "return": "return", "esc": "escape", "escape": "escape", "space": "space", "tab": "tab",
    "cursorarrow.rays": "click",
  ]

  /// A shortcut's keys as one line of `.text` keys reads them, set as a macOS menu sets "⌥⌘N": the modifiers in macOS's
  /// order (`ShortcutModifiers.menuOrdered`), modifiers and arrows as their characters in the letter's own font (an
  /// SF Symbol image kept its own width and baseline: "⌥E" too tight, "⇧→" off), the key as its upper-case letter, a
  /// few named keys as words ("esc", "space", "tab") with a thin space between them and the other keys.
  public static func textGlyphs(_ tokens: [String]) -> [TextGlyph] {
    let symbols = ShortcutModifiers.menuOrdered(tokens).map(Self.symbol(for:))
    return symbols.enumerated().map { index, symbol in
      if let word = menuWords[symbol] {
        // One thin space between a word and its neighbour: after the word when a key follows, before it otherwise.
        let next = symbols.indices.contains(index + 1) ? symbols[index + 1] : nil
        if let next, menuWords[next] == nil { return .text(word + "\u{2009}") }
        return .text((index == 0 ? "" : "\u{2009}") + word)
      }
      if let character = menuCharacters[symbol] { return .text(character) }
      switch Self.kind(of: symbol) {
      case .singleCharacter, .special: return .text(symbol.uppercased())
      case .slash: return .text("/")
      case .symbol: return .symbol(symbol)
      }
    }
  }

  /// `textGlyphs` as one run of text in one font, no kerning added: the spacing a menu's "⌘Z" has. Each key in its own
  /// square cap left a cap's width of air between ⌘ and Z.
  public static func textKeys(_ tokens: [String], size: CGFloat) -> Text {
    var line = Text(verbatim: "")
    var run = ""
    for glyph in textGlyphs(tokens) {
      switch glyph {
      case .text(let text): run += text
      case .symbol(let name):
        line = line + Text(verbatim: run) + Text(Image(systemName: name))
        run = ""
      }
    }
    return (line + Text(verbatim: run)).font(.system(size: size * 0.72, weight: .semibold, design: .rounded))
  }

  /// The keys as VoiceOver says them, in the order they're drawn: "option E", "option command left arrow".
  public static func spokenKeys(_ tokens: [String]) -> String {
    ShortcutModifiers.menuOrdered(tokens).map { token in
      let symbol = Self.symbol(for: token)
      if let name = spokenNames[symbol] { return name }
      if let character = menuCharacters[symbol] { return character }
      return token.count == 1 ? token.uppercased() : token
    }.joined(separator: " ")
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
      .accessibilityLabel(Text(verbatim: KeycapView.spokenKeys(tokens)))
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

/// A shortcut's keys as the app's glass keycaps (recipe 2: Lazy Search's `BarKeys`, which live in the app), for
/// DewCore's views that show keys: given through the environment (`glassKeys`) where the app hosts them. Called with the
/// keys in the order to show them.
public typealias GlassKeys = @MainActor ([String]) -> AnyView

extension EnvironmentValues {
  /// The app's glass keycaps (`GlassKeys`): Settings › Shortcuts' keys (2026-11-27). Nil: a view's own keys.
  @Entry public var glassKeys: GlassKeys? = nil
}
