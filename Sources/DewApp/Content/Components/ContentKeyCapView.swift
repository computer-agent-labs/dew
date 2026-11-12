import DewCore
import SwiftUI

/// Key cap.
///
/// Tokens: modifiers ("command", "option", "control", "shift", "function"), named keys ("return", "esc", "space",
/// "arrow.right", …) or a character. Single characters are upper-cased rounded text, a few words are drawn as text
/// ("shift", "space", "esc", …), everything else is an SF Symbol ("command" → ⌘).
struct ContentKeyCapView: View {
  enum Style: Equatable {
    case primary, secondary, plain, text
    case actionButton(ActionButtonStyle.Role)
  }

  enum CharacterType { case singleCharacter, slash, symbol, specialCharacter }

  @Environment(Palette.self) private var palette

  let keyboardShortcut: String
  var highlighted = false
  var poppedOutEffect = false
  var size: CGFloat = 24
  var style: Style = .primary
  var filled = true

  static let specialCharacters: Set<String> = [";", "[", "]", ",", "space", "tab", "esc", "shift"]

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

  static func characterType(of symbol: String) -> CharacterType {
    if specialCharacters.contains(symbol) { return .specialCharacter }
    if symbol == "/" { return .slash }
    if symbol.count == 1 || symbol.allSatisfy(\.isNumber) { return .singleCharacter }
    return .symbol
  }

  private var symbol: String { Self.symbol(for: keyboardShortcut) }
  private var characterType: CharacterType { Self.characterType(of: symbol) }

  private var isActionButton: Bool {
    if case .actionButton = style { return true }
    return false
  }

  private var fontSize: CGFloat {
    if isActionButton { return 13 }
    switch characterType {
    case .specialCharacter, .symbol: return size * 0.7
    case .singleCharacter, .slash: return size * 0.75
    }
  }

  private var foregroundColor: Color {
    switch style {
    case .primary, .secondary:
      return poppedOutEffect ? backgroundColor(poppedOut: false) : palette.background.highlighted(highlighted ? .low : nil)
    case .text, .plain:
      return highlighted ? .primary : .secondary
    case .actionButton(let role):
      return ActionButtonStyle.colors(for: role, background: palette.background, accent: palette.accent).foreground.opacity(highlighted ? 1 : 0.5)
    }
  }

  private func backgroundColor(poppedOut: Bool) -> Color {
    guard !poppedOut else { return palette.background }
    switch style {
    case .primary: return palette.accent.highlighted(highlighted ? .mild : nil)
    case .secondary: return palette.accentAlt.highlighted(highlighted ? .mild : nil)
    case .plain: return Color.secondary.opacity(0.7)
    case .text, .actionButton: return .clear
    }
  }

  var body: some View {
    ZStack {
      if !isActionButton {
        Image(systemName: "square.fill")
          .foregroundStyle(Color.clear)
          .font(.system(size: size, weight: .regular, design: .monospaced))
      }

      Group {
        if filled {
          RoundedRectangle(cornerRadius: 3, style: .continuous).fill(backgroundColor(poppedOut: poppedOutEffect))
        } else {
          RoundedRectangle(cornerRadius: 3, style: .continuous).stroke(backgroundColor(poppedOut: poppedOutEffect), lineWidth: 1.5)
        }
      }
      .padding(.vertical, 1)
      .frame(height: size)
      .frame(maxWidth: .infinity)
      .layoutPriority(-1)

      label
        .foregroundStyle(filled ? foregroundColor : backgroundColor(poppedOut: poppedOutEffect))
        .lineLimit(1)
        .padding(isActionButton ? 0 : 1)
    }
    .contentApplyIf(poppedOutEffect) {
      $0.compositingGroup()
        .shadow(color: .black.opacity(0.02), radius: 2)
        .shadow(color: .primary.opacity(0.5), radius: 1, y: 1)
        .shadow(color: .black.opacity(0.02), radius: 2)
    }
    .padding(.horizontal, 2)
  }

  @ViewBuilder
  private var label: some View {
    switch characterType {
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
    case .specialCharacter:
      Text(symbol)
        .font(.system(size: fontSize, weight: .medium, design: .rounded))
        .padding(.bottom, isActionButton ? 0 : 2)
        .padding(.horizontal, isActionButton ? 0 : 5)
    }
  }
}

/// A row of key caps (`ForEach(shortcuts) { KeyboardShortcutView(...) }`), modifiers in macOS's order (⌥⌘←); `.text`
/// keys as one tight line of text (DewCore's `KeycapText`, as Settings › Shortcuts draws them).
struct ContentKeyCapRow: View {
  let keys: [String]
  var highlighted = false
  var size: CGFloat = 24
  var style: ContentKeyCapView.Style = .primary
  var spacing: CGFloat = 0

  var body: some View {
    if style == .text {
      // One run of text, not a cap per key: "⌘Z", not "⌘  Z".
      KeycapText(tokens: keys, size: size, highlighted: highlighted)
    } else {
      HStack(spacing: spacing) {
        ForEach(Array(ShortcutModifiers.menuOrdered(keys).enumerated()), id: \.offset) { _, key in
          ContentKeyCapView(keyboardShortcut: key, highlighted: highlighted, size: size, style: style)
        }
      }
    }
  }
}

extension View {
  /// Conditional modifier chain (the old `.if`).
  @ViewBuilder
  func contentApplyIf<Transformed: View>(_ condition: Bool, _ transform: (Self) -> Transformed) -> some View {
    if condition { transform(self) } else { self }
  }
}
