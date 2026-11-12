import AppKit
import Observation
import SwiftUI

/// An image's accent colour as the command image cache keeps it (`CommandImageCache.accentColor`): SwiftUI's `Color`
/// here; the AppKit twin's is `NSColor`.
public typealias ThemeAccentColor = Color

func makeThemeAccentColor(_ rgba: RGBA) -> ThemeAccentColor { Color(rgba: rgba) }

private struct CommandImageCacheKey: EnvironmentKey {
  static let defaultValue: CommandImageCache? = nil
}

private struct CommandImagesOfflineKey: EnvironmentKey {
  static let defaultValue = false
}

public extension EnvironmentValues {
  var commandImageCache: CommandImageCache? {
    get { self[CommandImageCacheKey.self] }
    set { self[CommandImageCacheKey.self] = newValue }
  }

  /// Icons below come only from this Mac (`CommandImageCache.image(for:offline:)`): Lazy Search in private browsing.
  var commandImagesOffline: Bool {
    get { self[CommandImagesOfflineKey.self] }
    set { self[CommandImagesOfflineKey.self] = newValue }
  }
}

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

/// Renders an `IconSpec`.
///
/// Glyphs (SF Symbols, custom symbols, emoji) are laid out in a `size` × (`overrideHeight` ?? `size`) box and are never
/// clipped to it: a symbol drawn with a font keeps its natural width, which for badge / wide symbols
/// (`folder.badge.minus`, `plus.rectangle.on.folder`, …) is wider than the box. The first port clipped every icon kind
/// to the box, which cut those symbols' right edge. Only a loaded remote image is clipped: to its box (it is drawn
/// `.fill`, which overflows for non-square images), to `imageCornerRadius`, or to a circle (`applyCircleMask`,
/// avatars). An image icon's fallback glyph (not loaded yet, or no image) is drawn like any glyph, never masked.
public struct IconGlyph: View {
  @Environment(\.commandImageCache) private var cache
  @Environment(\.commandImagesOffline) private var offline
  public let icon: IconSpec
  public var color: Color?
  public var font: Font?
  public var size: CGFloat?
  public var overrideHeight: CGFloat?
  /// Mask a loaded image with a circle.
  public var applyCircleMask: Bool
  /// Round a loaded image's corners (the callers' old `smoothCornerRadius(isIconLike ? 0 : r)`, which also clipped
  /// the fallback glyph and, at radius 0, every glyph).
  public var imageCornerRadius: CGFloat?
  /// Old `renderModeOverride: .template` (command-bar rows): SF Symbols are drawn as resizable template images scaled
  /// to fit the box (`.resizable()` with `.aspectRatio(.fit)`), so
  /// every row glyph fills its 20 × 17 slot and none overflows it.
  public var templateRendering: Bool
  /// Extract the image's accent colour as soon as it loads (rows whose highlight uses it in Magic).
  public var wantsAccent: Bool

  public init(icon: IconSpec, color: Color? = nil, font: Font? = nil, size: CGFloat? = 40, overrideHeight: CGFloat? = nil,
              applyCircleMask: Bool = false, imageCornerRadius: CGFloat? = nil, templateRendering: Bool = false,
              wantsAccent: Bool = false) {
    self.icon = icon
    self.color = color
    self.font = font
    self.size = size
    self.overrideHeight = overrideHeight
    self.applyCircleMask = applyCircleMask
    self.imageCornerRadius = imageCornerRadius
    self.templateRendering = templateRendering
    self.wantsAccent = wantsAccent
  }

  private var height: CGFloat? { overrideHeight ?? size }

  public var body: some View {
    switch icon {
    case .symbol(let name):
      textIcon(name)
    case .custom(let name):
      // Custom symbol assets (`dew.sparkle`, `dew.sparkle.filled`, `dew.logo.fill`) from the design-system catalog.
      DewImage.symbol(name)
        .font(font ?? .system(size: 30))
        .foregroundColor(color)
        .frame(width: size, height: height, alignment: .center)
    case .favicon(let page, let fallback):
      remote(FaviconURL.forPage(page), fallback: fallback, plate: true)
    case .image(let url, let fallback):
      remote(url, fallback: fallback)
    case .shortcuts(let keys, let changedTo):
      shortcuts(keys, changedTo: changedTo)
    case .asset(let name):
      // Old `.assetImage(named:)` (fill, unclipped): a bundled logo from the app's asset catalogue.
      Image(name)
        .resizable()
        .aspectRatio(contentMode: .fit)
        .frame(width: size, height: height)
    }
  }

  @ViewBuilder private func textIcon(_ name: String) -> some View {
    if name.isEmpty {
      // Old `.icon("")`: an empty slot.
      Color.clear.frame(width: size, height: height)
    } else {
      classifiedTextIcon(name)
    }
  }

  @ViewBuilder private func classifiedTextIcon(_ name: String) -> some View {
    switch IconTextKind.classify(name) {
    case .emoji(let emoji):
      Text(emoji)
        .font(font)
        .frame(width: size, height: height)
    case .custom(let symbol):
      // Like `.custom`: the symbol at the font's size, never scaled to the box.
      DewImage.symbol(symbol)
        .font(font ?? .system(size: 30))
        .foregroundColor(color)
        .frame(width: size, height: height, alignment: .center)
    case .symbol(let symbol):
      if templateRendering {
        Image(systemName: symbol)
          .renderingMode(.template)
          .resizable()
          .aspectRatio(contentMode: .fit)
          .font(font)
          .foregroundColor(color)
          .frame(width: size, height: height, alignment: .center)
      } else {
        Image(systemName: symbol)
          .font(font)
          .foregroundColor(color)
          .frame(width: size, height: height, alignment: .center)
      }
    }
  }

  private var imageShape: AnyShape {
    if applyCircleMask { return AnyShape(Circle()) }
    if let imageCornerRadius { return AnyShape(RoundedRectangle(cornerRadius: imageCornerRadius, style: .circular)) }
    return AnyShape(Rectangle())
  }

  /// `plate`: a page's site icon (`.favicon`), which may get a plate (`FaviconPlate`); not avatars or uploaded images.
  @ViewBuilder private func remote(_ url: URL?, fallback: String, plate: Bool = false) -> some View {
    if let url, let image = cache?.image(for: url, wantsAccent: wantsAccent, offline: offline) {
      Image(nsImage: image)
        .resizable()
        .aspectRatio(contentMode: .fill)
        .frame(width: size, height: height)
        .clipShape(imageShape)
        // A black (or white) see-through site icon on a surface of its own lightness gets a faint plate.
        .applyIf(plate) { $0.modifier(FaviconPlate(image: image, cornerRadius: imageCornerRadius ?? 3)) }
    } else {
      textIcon(fallback)
    }
  }

  @ViewBuilder private func shortcuts(_ keys: [String], changedTo: [String]?) -> some View {
    let keySize = (size ?? 24) * (2 / 3)
    HStack(spacing: 2) {
      ForEach(Array(keys.enumerated()), id: \.offset) { _, key in KeycapView(token: key, size: keySize, style: .primary) }
      if let changedTo {
        Text("is now")
          .font(.system(size: keySize * 0.5, weight: .semibold, design: .rounded))
          .foregroundColor(.secondary)
          .padding(.horizontal, 4)
        ForEach(Array(changedTo.enumerated()), id: \.offset) { _, key in KeycapView(token: key, size: keySize, style: .primary) }
      }
    }
    .padding(.vertical, keySize / 6)
  }
}

/// Command-bar row glyph: SF Symbols as template images fitted into a 20 × 17 box, favicons / images 20 × 20 with
/// 3 pt rounded corners. Only images are clipped. The
/// first version drew symbols at their natural 16 pt size (it ignored `templateRendering`) and clipped them to the box
/// twice (`IconGlyph`'s rectangle, then the row's `smoothCornerRadius(0)`), so `folder.badge.minus` (archive / delete
/// workspace), 22 pt wide, lost the right of its badge.
public struct CommandRowIcon: View {
  public static let size: CGFloat = 20
  public static let glyphHeight: CGFloat = 17

  public let icon: IconSpec
  public var color: Color?
  public var wantsAccent: Bool

  public init(icon: IconSpec, color: Color? = nil, wantsAccent: Bool = false) {
    self.icon = icon
    self.color = color
    self.wantsAccent = wantsAccent
  }

  public var body: some View {
    IconGlyph(icon: icon, color: color, font: .system(size: 16), size: Self.size,
              overrideHeight: icon.isIconLike ? Self.glyphHeight : nil, imageCornerRadius: 3, templateRendering: true,
              wantsAccent: wantsAccent)
      .rotationEffect(.degrees(icon == .symbol("safari") ? -90 : 0))
  }
}
