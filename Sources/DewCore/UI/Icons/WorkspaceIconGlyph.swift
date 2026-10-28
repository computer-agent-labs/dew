import AppKit
import SwiftUI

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

public struct SidebarGlyphView: View {
  public let icon: String
  public var color: Color?

  public init(icon: String, color: Color? = nil) {
    self.icon = icon
    self.color = color
  }

  public var body: some View {
    switch SidebarGlyph.resolve(icon) {
    case .emoji(let e):
      Text(e)
    case .symbol(let name):
      Image(systemName: name)
        .applyIf(color != nil) { $0.foregroundStyle(color ?? .primary) }
    case .custom(let symbol):
      DewImage.symbol(symbol)
        .applyIf(color != nil) { $0.foregroundStyle(color ?? .primary) }
    }
  }
}

/// `IconViewPrime` for workspace icons (emoji / SF Symbol / "<letter>.circle.fill" / image / site favicon), with the
/// loaded image (if any) passed in.
///
/// Only a loaded image is clipped (`imageCornerRadius`; it is drawn `.fill` in its `size` box). Glyphs are never
/// clipped: the tile, the workspace header and the title-bar breadcrumb used to clip the glyph's own layout box
/// (`smoothCornerRadius(0 / 5 / 4)`), which rounded off the corners of square symbols and emoji (`folder.fill`,
/// `creditcard.fill`, `y.square.fill`…) and cut whatever a symbol draws past its layout box.
public struct WorkspaceIconGlyph: View {
  public let icon: WorkspaceIcon
  public var image: NSImage?
  public var color: Color?
  public var font: Font?
  public var size: CGFloat
  /// `ignoreSizeForIcons`: glyphs keep their natural size (images still use `size`).
  public var ignoreSizeForIcons: Bool
  public var imageCornerRadius: CGFloat?
  /// With `ignoreSizeForIcons`: a symbol whose natural layout is wider than this is drawn as a resizable image fitted to
  /// `maxGlyphWidth − fittedWidthInset` of ink instead. For fixed slots: the workspace header's 35 pt button
  /// (`person.3.fill` at 20 pt is 41 pt wide) and the 38 pt tile.
  public var maxGlyphWidth: CGFloat?

  /// Fitted ink width = `maxGlyphWidth − 6`, which never enlarges a symbol at the sizes it is used with (measured over
  /// every SF Symbol: wider than 33 pt at 20 pt, each has at least 27.5 pt of ink; wider than 38 pt at 18 pt medium /
  /// semibold, at least 33 pt).
  public static let fittedWidthInset: CGFloat = 6

  public init(icon: WorkspaceIcon, image: NSImage? = nil, color: Color? = nil, font: Font? = nil, size: CGFloat = 40,
              ignoreSizeForIcons: Bool = false, imageCornerRadius: CGFloat? = nil, maxGlyphWidth: CGFloat? = nil) {
    self.icon = icon
    self.image = image
    self.color = color
    self.font = font
    self.size = size
    self.ignoreSizeForIcons = ignoreSizeForIcons
    self.imageCornerRadius = imageCornerRadius
    self.maxGlyphWidth = maxGlyphWidth
  }

  public var body: some View {
    switch icon {
    case .symbolOrEmoji(let s):
      glyph(s)
    case .image(_, let fallback), .favicon(_, let fallback):
      if let image {
        Image(nsImage: image)
          .resizable()
          .aspectRatio(contentMode: .fill)
          .frame(width: size, height: size)
          .clipShape(RoundedRectangle(cornerRadius: imageCornerRadius ?? 0, style: .circular))
      } else {
        glyph(fallback)
      }
    }
  }

  @ViewBuilder
  private func glyph(_ s: String) -> some View {
    let natural = SidebarGlyphView(icon: s, color: color).applyIf(font != nil) { $0.font(font) }
    if !ignoreSizeForIcons {
      // Natural size, centred in the box (overflowing it if bigger). An emoji is text: proposed less than its own
      // size (15 pt is 21 × 19 pt, more than the mini-window's 18 pt "Open in" box) it draws cut flat at the top.
      natural.fixedSize().frame(width: size, height: size)
    } else if let maxGlyphWidth, case .symbol(let name) = SidebarGlyph.resolve(s) {
      // The natural glyph if it fits the width, else the same symbol scaled down to fit it.
      ViewThatFits(in: .horizontal) {
        natural
        Image(systemName: name)
          .resizable()
          .aspectRatio(contentMode: .fit)
          .applyIf(font != nil) { $0.font(font) }
          .applyIf(color != nil) { $0.foregroundStyle(color ?? .primary) }
          .frame(width: maxGlyphWidth - Self.fittedWidthInset)
      }
      .frame(maxWidth: maxGlyphWidth)
    } else {
      natural
    }
  }
}
