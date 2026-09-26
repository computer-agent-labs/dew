import AppKit
import Observation
import DewCore
import SwiftUI

/// Remote image cache for favicons / extension icons (loads through `CommandContext.image(for:)`, then URLSession).
@MainActor
@Observable
final class CommandImageCache {
  private var images: [URL: NSImage] = [:]
  @ObservationIgnored private var inFlight: Set<URL> = []
  @ObservationIgnored private var failed: Set<URL> = []
  @ObservationIgnored var loader: ((URL) async -> NSImage?)?
  /// Allow direct network loads (favicons from Google's s2 service); disabled for snapshots/tests.
  @ObservationIgnored var allowsNetwork = true

  init(loader: ((URL) async -> NSImage?)? = nil) { self.loader = loader }

  func image(for url: URL) -> NSImage? {
    if let image = images[url] { return image }
    load(url)
    return nil
  }

  func store(_ image: NSImage, for url: URL) { images[url] = image }

  /// Already-loaded image, without starting a load.
  func storedImage(for url: URL) -> NSImage? { images[url] }

  @ObservationIgnored private var accents: [URL: Color?] = [:]

  /// Accent key colour of a loaded image, used by the Magic colour scheme.
  func accentColor(for url: URL) -> Color? {
    guard let image = image(for: url) else { return nil }
    if let cached = accents[url] { return cached }
    let accent = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
      .flatMap { KeyColorExtraction.colors(of: $0, precision: .low).accent }
      .map { Color(rgba: $0) }
    accents[url] = accent
    return accent
  }

  private func load(_ url: URL) {
    guard !inFlight.contains(url), !failed.contains(url) else { return }
    inFlight.insert(url)
    Task { @MainActor [weak self] in
      guard let self else { return }
      var image = url.isFileURL ? NSImage(contentsOf: url) : nil
      if image == nil { image = await self.loader?(url) }
      if image == nil, self.allowsNetwork, url.scheme == "https" || url.scheme == "http" {
        if let (data, response) = try? await URLSession.shared.data(from: url), (response as? HTTPURLResponse)?.statusCode == 200 {
          image = NSImage(data: data)
        }
      }
      self.inFlight.remove(url)
      if let image { self.images[url] = image } else { self.failed.insert(url) }
    }
  }
}

private struct CommandImageCacheKey: EnvironmentKey {
  static let defaultValue: CommandImageCache? = nil
}

extension EnvironmentValues {
  var commandImageCache: CommandImageCache? {
    get { self[CommandImageCacheKey.self] }
    set { self[CommandImageCacheKey.self] = newValue }
  }
}

extension IconSpec {
  /// URL of the remote image this icon shows, if any.
  var imageURL: URL? {
    switch self {
    case .favicon(let page, _): return FaviconURL.forPage(page)
    case .image(let url, _): return url
    default: return nil
    }
  }
}

/// Old `IconView` rules for a string icon.
enum IconTextKind: Equatable {
  case emoji(String)
  case symbol(String)

  static func classify(_ icon: String) -> IconTextKind {
    if isSingleEmoji(icon) { return .emoji(icon) }
    if icon.count == 1, let c = icon.first, c.isLetter || c.isNumber { return .symbol("\(icon.lowercased()).circle.fill") }
    if IconText.isSFSymbol(icon) { return .symbol(icon) }
    return .symbol("circle.dashed")
  }

  static func isSingleEmoji(_ s: String) -> Bool {
    guard s.count == 1, let character = s.first else { return false }
    return character.unicodeScalars.contains { $0.properties.isEmojiPresentation || ($0.properties.isEmoji && $0.value > 0x238C) }
  }
}

/// Renders an `IconSpec`.
struct IconGlyph: View {
  @Environment(\.commandImageCache) private var cache
  let icon: IconSpec
  var color: Color?
  var font: Font?
  var size: CGFloat? = 40
  var overrideHeight: CGFloat?
  var applyCircleMask = false
  var templateRendering = false

  var body: some View {
    Group {
      switch icon {
      case .symbol(let name):
        textIcon(name)
      case .custom(let name):
        // Custom symbol assets (`dew.sparkle`, `dew.sparkle.filled`, `dew.logo.fill`) from the design-system catalog.
        DewImage.symbol(name)
          .font(font ?? .system(size: 30))
          .foregroundColor(color)
          .frame(width: size, height: overrideHeight ?? size, alignment: .center)
      case .favicon(let page, let fallback):
        remote(FaviconURL.forPage(page), fallback: fallback)
      case .image(let url, let fallback):
        remote(url, fallback: fallback)
      case .shortcuts(let keys, let changedTo):
        shortcuts(keys, changedTo: changedTo)
      }
    }
    .clipShape(applyCircleMask ? AnyShape(Circle()) : AnyShape(Rectangle()))
  }

  @ViewBuilder private func textIcon(_ name: String) -> some View {
    if name.isEmpty {
      // Old `.icon("")`: an empty slot.
      Color.clear.frame(width: size, height: overrideHeight ?? size)
    } else {
      classifiedTextIcon(name)
    }
  }

  @ViewBuilder private func classifiedTextIcon(_ name: String) -> some View {
    switch IconTextKind.classify(name) {
    case .emoji(let emoji):
      Text(emoji)
        .font(font)
        .frame(width: size, height: overrideHeight ?? size)
    case .symbol(let symbol):
      Image(systemName: symbol)
        .font(font)
        .foregroundColor(color)
        .frame(width: size, height: overrideHeight ?? size, alignment: .center)
    }
  }

  @ViewBuilder private func remote(_ url: URL?, fallback: String) -> some View {
    if let url, let image = cache?.image(for: url) {
      Image(nsImage: image)
        .resizable()
        .aspectRatio(contentMode: .fill)
        .frame(width: size, height: overrideHeight ?? size)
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
