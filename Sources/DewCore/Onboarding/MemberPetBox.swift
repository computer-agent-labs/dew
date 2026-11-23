import AppKit
import SwiftUI

/// The mascot's pet name ("NIBBLES") in a retro game's dialogue box: Press Start 2P in dark ink on white, inside a 2 pt
/// dark border with a 1 pt dark line 2 pt in from it. The same in light and dark; the mascot's label already says it.
/// On the Welcome member card and in Settings › Account.
public struct MemberPetBox: View {
  let name: String
  private static let ink = Color(red: 0x15 / 255, green: 0x17 / 255, blue: 0x1E / 255)

  public init(name: String) {
    self.name = name
  }

  public var body: some View {
    PixelWord(text: name.uppercased(), size: 9)
      .foregroundStyle(Self.ink)
      .frame(height: 12)
      .padding(.vertical, 7).padding(.horizontal, 9)
      .padding(2)
      .background(Color.white, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
      .overlay { RoundedRectangle(cornerRadius: 1, style: .continuous).strokeBorder(Self.ink, lineWidth: 1).padding(4) }
      .overlay { RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Self.ink, lineWidth: 2) }
      .accessibilityHidden(true)
  }
}

/// Press Start 2P set by each letter's own ink instead of its fixed 8-pixel cell, one art pixel plus 0.5 pt apart, so a
/// narrow "I" leaves no hole ("PUDD ING").
struct PixelWord: View {
  let text: String
  let size: CGFloat

  var body: some View {
    HStack(spacing: size / 8 + 0.5) {
      ForEach(Array(Self.letters(text, size: size).enumerated()), id: \.offset) { _, letter in
        Text(verbatim: String(letter.character)).font(DewFont.pixel(size)).fixedSize()
          .offset(x: -letter.inkX)
          .frame(width: letter.inkWidth, alignment: .leading)
      }
    }
    .fixedSize()
  }

  /// Each letter's ink: where it starts in its cell and how wide it is (a cell's 6 pixels when the font can't say).
  static func letters(_ text: String, size: CGFloat) -> [(character: Character, inkX: CGFloat, inkWidth: CGFloat)] {
    DewFont.registerBundledFonts()
    let font = NSFont(name: DewFont.pixelPostScriptName, size: size)
    return text.map { character in
      var units = Array(String(character).utf16), glyphs = [CGGlyph](repeating: 0, count: units.count)
      guard let font, units.count == 1, CTFontGetGlyphsForCharacters(font, &units, &glyphs, 1) else {
        return (character, size / 8, size * 6 / 8)
      }
      var rect = CGRect.zero
      CTFontGetBoundingRectsForGlyphs(font, .horizontal, glyphs, &rect, 1)
      return rect.width > 0 ? (character, rect.minX, rect.width) : (character, 0, size * 3 / 8)
    }
  }
}
