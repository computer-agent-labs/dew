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
    Text(verbatim: name.uppercased())
      .font(DewFont.pixel(9))
      .tracking(0.5)
      .lineLimit(1)
      .fixedSize()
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
