import AppKit
import DewCore
import SwiftUI

/// An emoji or SF Symbol icon: a single emoji renders as text, a single
/// letter/digit as `<x>.circle.fill`, a known SF Symbol as the symbol, anything else as `circle.dashed`.
struct ContentIconView: View {
  let icon: String
  var color: Color?

  enum Kind: Equatable { case emoji(String), symbol(String) }

  static func kind(of icon: String) -> Kind {
    if icon.isSingleEmoji { return .emoji(icon) }
    if icon.count == 1, let c = icon.first, c.isLetter || c.isNumber, c.isASCII {
      return .symbol("\(c.lowercased()).circle.fill")
    }
    if NSImage(systemSymbolName: icon, accessibilityDescription: nil) != nil { return .symbol(icon) }
    return .symbol("circle.dashed")
  }

  var body: some View {
    switch Self.kind(of: icon) {
    case .emoji(let emoji):
      Text(emoji)
    case .symbol(let name):
      Image(systemName: name)
        .contentApplyIf(color != nil) { $0.foregroundStyle(color ?? .primary) }
    }
  }
}

/// Icon of a modal / alert (`ModalDataIcon`): emoji / symbol, or an image (favicon).
enum ContentModalIcon {
  case icon(String)
  case image(NSImage)
}

/// The icon for the kinds the content area uses: fixed `size` frame, symbol/emoji
/// scaled to fit, images filled.
struct ContentIconPrime: View {
  let icon: ContentModalIcon
  var color: Color?
  var font: Font?
  var size: CGFloat? = 40

  var body: some View {
    switch icon {
    case .icon(let name):
      // An emoji is wider than its point size (🙌 at 30 pt is about 37 wide): it keeps its own size, centered, so a
      // `size` frame as wide as the font doesn't cut its sides off.
      ContentIconView(icon: name, color: color)
        .font(font)
        .aspectRatio(contentMode: .fit)
        .fixedSize()
        .frame(width: size, height: size, alignment: .center)
    case .image(let image):
      Image(nsImage: image)
        .resizable()
        .aspectRatio(contentMode: .fill)
        .frame(width: size, height: size)
    }
  }
}
