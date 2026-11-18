import SwiftUI

/// Key cap (filled, not highlighted): r3 continuous, height = size, at least square;
/// fill accent (primary) / accentAlt (secondary); glyph in the frame colour.
public struct DewKeyCap: View {
  public enum Style: Sendable { case primary, secondary }

  let key: String
  var size: CGFloat = 24
  var style: Style = .primary
  var fill: Color?
  var ink: Color?
  var hairline: Color?
  @Environment(Palette.self) private var palette: Palette?

  public init(key: String, size: CGFloat = 24, style: Style = .primary, fill: Color? = nil, ink: Color? = nil, hairline: Color? = nil) {
    self.key = key
    self.size = size
    self.style = style
    self.fill = fill
    self.ink = ink
    self.hairline = hairline
  }

  private enum Kind { case singleCharacter, slash, symbol, specialCharacter }

  /// The shared key table (`KeyGlyph`): "arrow.right" draws a right arrow, never the name.
  private var symbol: String { KeyGlyph.symbol(for: key) }

  private var kind: Kind {
    let s = symbol
    if [";", "[", "]", ","].contains(s) || KeyGlyph.words.contains(s) { return .specialCharacter }
    if s == "/" { return .slash }
    if KeyGlyph.symbolNames.contains(s) { return .symbol }
    if s.count == 1 || s.allSatisfy(\.isNumber) { return .singleCharacter }
    return .specialCharacter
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
        .foregroundStyle(fill ?? (style == .primary ? theme.accent : theme.accentAlt))
        .overlay {
          if let hairline {
            RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(hairline, lineWidth: 0.5).padding(.vertical, 1)
          }
        }
        .frame(height: size)
        .frame(maxWidth: .infinity)
        .layoutPriority(-1)

      glyph
        .foregroundStyle(ink ?? theme.background)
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
