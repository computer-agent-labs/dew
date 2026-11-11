import SwiftUI

/// Key cap (filled, not highlighted): r3 continuous, height = size, at least square;
/// fill accent (primary) / accentAlt (secondary); glyph in the frame colour.
public struct DewKeyCap: View {
  public enum Style: Sendable { case primary, secondary }

  let key: String
  var size: CGFloat = 24
  var style: Style = .primary
  @Environment(Palette.self) private var palette: Palette?

  public init(key: String, size: CGFloat = 24, style: Style = .primary) {
    self.key = key
    self.size = size
    self.style = style
  }

  private enum Kind { case singleCharacter, slash, symbol, specialCharacter }

  private var symbol: String {
    switch key {
    case " ": return "space"
    case "\t": return "tab"
    case "\r": return "return"
    case "delete", "\u{7F}": return "delete.left"
    case "function": return "globe"
    case ">": return "chevron.right"
    case "<": return "chevron.left"
    case "→": return "arrow.right"
    case "←": return "arrow.left"
    case "↑": return "arrow.up"
    case "↓": return "arrow.down"
    case "+": return "plus"
    case "-": return "minus"
    case "?": return "questionmark"
    case "!": return "exclamationmark"
    case "$": return "dollarsign"
    case "@": return "at"
    case "click": return "cursorarrow.rays"
    default: return key.lowercased()
    }
  }

  private var kind: Kind {
    let s = symbol
    if [";", "[", "]", ",", "space", "tab", "esc", "shift"].contains(s) { return .specialCharacter }
    if s == "/" { return .slash }
    if s.count == 1 || s.allSatisfy(\.isNumber) { return .singleCharacter }
    return .symbol
  }

  private var fontSize: CGFloat {
    switch kind {
    case .specialCharacter, .symbol: return size * 0.7
    case .singleCharacter, .slash: return size * 0.75
    }
  }

  public var body: some View {
    let theme = CommandTheme(palette)
    ZStack {
      Image(systemName: "square.fill")
        .foregroundStyle(Color.clear)
        .font(.system(size: size, weight: .regular, design: .monospaced))

      RoundedRectangle(cornerRadius: 3, style: .continuous)
        .padding(.vertical, 1)
        .foregroundStyle(style == .primary ? theme.accent : theme.accentAlt)
        .frame(height: size)
        .frame(maxWidth: .infinity)
        .layoutPriority(-1)

      glyph
        .foregroundStyle(theme.background)
        .lineLimit(1)
        .padding(1)
    }
    .padding(.horizontal, 2)
  }

  @ViewBuilder
  private var glyph: some View {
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
    case .specialCharacter:
      Text(symbol)
        .font(.system(size: fontSize, weight: .medium, design: .rounded))
        .padding(.bottom, 2)
        .padding(.horizontal, 5)
    }
  }
}
