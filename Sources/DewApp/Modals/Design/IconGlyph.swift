import AppKit
import Observation
import DewCore
import SwiftUI

/// Remote image cache for favicons / extension icons (loads through `CommandContext.image(for:)`, then URLSession).
///
/// Each URL has its own observable entry, so a finished load only invalidates the views showing that URL. Accent
/// colours (Magic colour scheme) are extracted off the main actor; views only read cached values. URLs requested with
/// `wantsAccent` get their accent extracted before the image is published, so a row never shows its favicon without
/// its accent.
@MainActor
final class CommandImageCache {
  @MainActor
  @Observable
  final class Entry {
    fileprivate(set) var image: NSImage?
    /// `nil` = not extracted yet; `.some(nil)` = the image has no accent.
    fileprivate(set) var accent: Color??
    @ObservationIgnored fileprivate var loading = false
    @ObservationIgnored fileprivate var failed = false
    @ObservationIgnored fileprivate var wantsAccent = false
    @ObservationIgnored fileprivate var extracting = false
  }

  private var entries: [URL: Entry] = [:]
  var loader: ((URL) async -> NSImage?)?
  /// Allow direct network loads (favicons from Google's s2 service); disabled for snapshots/tests.
  var allowsNetwork = true

  init(loader: ((URL) async -> NSImage?)? = nil) { self.loader = loader }

  private func entry(_ url: URL) -> Entry {
    if let entry = entries[url] { return entry }
    let entry = Entry()
    entries[url] = entry
    return entry
  }

  /// The loaded image (starts loading it otherwise). `wantsAccent`: also extract its accent (Magic highlight colour)
  /// as soon as it is available.
  func image(for url: URL, wantsAccent: Bool = false) -> NSImage? {
    let entry = entry(url)
    if wantsAccent && !entry.wantsAccent {
      entry.wantsAccent = true
      if let image = entry.image, entry.accent == nil { extractAccent(of: image, into: entry) }
    }
    if let image = entry.image { return image }
    load(url, into: entry)
    return nil
  }

  func store(_ image: NSImage, for url: URL) {
    let entry = entry(url)
    entry.image = image
    entry.accent = nil
    if entry.wantsAccent { extractAccent(of: image, into: entry) }
  }

  /// Accent key colour of a loaded image, used by the Magic colour scheme. `nil`
  /// until the image is loaded and its accent extracted (off the main actor).
  func accentColor(for url: URL) -> Color? {
    let entry = entry(url)
    if !entry.wantsAccent { entry.wantsAccent = true }
    guard let image = entry.image else {
      load(url, into: entry)
      return nil
    }
    if let accent = entry.accent { return accent }
    extractAccent(of: image, into: entry)
    return nil
  }

  /// `KeyColorExtraction` (CIKMeans) off the main actor.
  nonisolated static func accent(of image: CGImage) async -> RGBA? {
    await Task.detached(priority: .userInitiated) { KeyColorExtraction.colors(of: image, precision: .low).accent }.value
  }

  private func extractAccent(of image: NSImage, into entry: Entry) {
    guard !entry.extracting else { return }
    guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
      entry.accent = .some(nil)
      return
    }
    entry.extracting = true
    Task { @MainActor [weak self] in
      let accent = await Self.accent(of: cgImage)
      entry.extracting = false
      guard entry.image === image else {
        // `store` replaced the image meanwhile: extract the new one.
        if let current = entry.image, entry.accent == nil { self?.extractAccent(of: current, into: entry) }
        return
      }
      entry.accent = .some(accent.map { Color(rgba: $0) })
    }
  }

  private func load(_ url: URL, into entry: Entry) {
    guard !entry.loading, !entry.failed else { return }
    entry.loading = true
    Task { @MainActor [weak self] in
      var image = url.isFileURL ? NSImage(contentsOf: url) : nil
      if image == nil { image = await self?.loader?(url) }
      if image == nil, self?.allowsNetwork == true, url.scheme == "https" || url.scheme == "http" {
        if let (data, response) = try? await URLSession.shared.data(from: url), (response as? HTTPURLResponse)?.statusCode == 200 {
          image = NSImage(data: data)
        }
      }
      entry.loading = false
      guard let image else { entry.failed = true; return }
      // Publish the image together with its accent when a highlight colour needs it.
      if entry.wantsAccent, let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
        let accent = await Self.accent(of: cgImage)
        if entry.image == nil { entry.accent = .some(accent.map { Color(rgba: $0) }) }
      }
      if entry.image == nil { entry.image = image }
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
  /// Extract the image's accent colour as soon as it loads (rows whose highlight uses it in Magic).
  var wantsAccent = false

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
    if let url, let image = cache?.image(for: url, wantsAccent: wantsAccent) {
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
