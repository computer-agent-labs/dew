import AppKit
import Observation
import SwiftUI

/// Remote image cache for favicons / extension icons (loads through `CommandContext.image(for:)`, then URLSession).
///
/// Each URL has its own observable entry, so a finished load only invalidates the views showing that URL. Accent
/// colours (Magic colour scheme) are extracted off the main actor; views only read cached values. URLs requested with
/// `wantsAccent` get their accent extracted before the image is published, so a row never shows its favicon without
/// its accent.
@MainActor
public final class CommandImageCache {
  @MainActor
  @Observable
  final class Entry {
    fileprivate(set) var image: NSImage?
    /// `nil` = not extracted yet; `.some(nil)` = the image has no accent.
    fileprivate(set) var accent: Color??
    @ObservationIgnored fileprivate var loading = false
    /// When the last load found nothing: no new try until `failureRetryInterval` has passed (a draw after that tries
    /// again; it was never retried, so icons missed while offline stayed fallbacks until relaunch).
    @ObservationIgnored fileprivate var failedAt: Date?
    @ObservationIgnored fileprivate var wantsAccent = false
    @ObservationIgnored fileprivate var extracting = false
    /// An offline lookup ran (and found nothing): not repeated at every redraw; an online request still loads.
    @ObservationIgnored fileprivate var triedOffline = false
    /// `isOfflineOnly`'s answer for this URL, asked once (nil: not asked yet).
    @ObservationIgnored fileprivate var offlineOnly: Bool?
  }

  private var entries: [URL: Entry] = [:]
  public var loader: ((URL) async -> NSImage?)?
  /// Offline lookups (`image(for:offline:)`): the icons already on this Mac, never the network.
  public var offlineLoader: ((URL) async -> NSImage?)?
  /// Allow direct network loads (favicons from Google's s2 service); disabled for snapshots/tests.
  public var allowsNetwork = true
  /// How long a URL whose load found nothing is left alone before a draw asks for it again.
  var failureRetryInterval: TimeInterval = 60
  var now: () -> Date = Date.init
  /// The app's privacy decision for a URL (a private page's icon, its favicon or its site's from Google:
  /// `FaviconLoader.isPrivateIcon`): true, it is only looked up on this Mac (`offlineLoader`), whatever view asks and
  /// whether or not it asked `offline`; never through `loader` or the fallback session (2026-10-12).
  public var isOfflineOnly: ((URL) -> Bool)?

  public init(loader: ((URL) async -> NSImage?)? = nil) { self.loader = loader }

  private func entry(_ url: URL) -> Entry {
    if let entry = entries[url] { return entry }
    let entry = Entry()
    entries[url] = entry
    return entry
  }

  /// The loaded image (starts loading it otherwise). `wantsAccent`: also extract its accent (Magic highlight colour)
  /// as soon as it is available. `offline` (Lazy Search in private browsing, `\.commandImagesOffline`): only an image
  /// already loaded or on this Mac (`offlineLoader`), so nothing typed or listed there reaches a server.
  public func image(for url: URL, wantsAccent: Bool = false, offline: Bool = false) -> NSImage? {
    let entry = entry(url)
    if wantsAccent && !entry.wantsAccent {
      entry.wantsAccent = true
      if let image = entry.image, entry.accent == nil { extractAccent(of: image, into: entry) }
    }
    if let image = entry.image { return image }
    if offline { loadOffline(url, into: entry) } else { load(url, into: entry) }
    return nil
  }

  public func store(_ image: NSImage, for url: URL) {
    let entry = entry(url)
    entry.image = image
    entry.accent = nil
    if entry.wantsAccent { extractAccent(of: image, into: entry) }
  }

  /// Accent key colour of a loaded image, used by the Magic colour scheme. `nil`
  /// until the image is loaded and its accent extracted (off the main actor). `offline`: as in `image(for:offline:)`.
  public func accentColor(for url: URL, offline: Bool = false) -> Color? {
    let entry = entry(url)
    if !entry.wantsAccent { entry.wantsAccent = true }
    guard let image = entry.image else {
      if offline { loadOffline(url, into: entry) } else { load(url, into: entry) }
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

  /// Direct loads when `loader` found nothing (tests swap it).
  var fallbackSession = URLSession(configuration: .ephemeral)

  /// Whether a load may start: none running, and no failure within `failureRetryInterval` (an older one is let go).
  private func mayLoad(_ entry: Entry) -> Bool {
    guard !entry.loading else { return false }
    if let failedAt = entry.failedAt {
      guard now().timeIntervalSince(failedAt) >= failureRetryInterval else { return false }
      entry.failedAt = nil
    }
    return true
  }

  private func load(_ url: URL, into entry: Entry) {
    guard mayLoad(entry) else { return }
    if entry.offlineOnly == nil { entry.offlineOnly = isOfflineOnly?(url) == true }
    if entry.offlineOnly == true { return loadOffline(url, into: entry) }
    entry.loading = true
    Task { @MainActor [weak self] in
      var image = url.isFileURL ? NSImage(contentsOf: url) : nil
      if image == nil { image = await self?.loader?(url) }
      // (Asked again: the URL may have become a private page's icon while the loader looked.)
      if image == nil, self?.allowsNetwork == true, self?.isOfflineOnly?(url) != true, url.scheme == "https" || url.scheme == "http" {
        // Ephemeral: the loader (shared HTTP cache) already failed for this URL, and it may be a private page's icon.
        if let session = self?.fallbackSession, let (data, response) = try? await session.data(from: url),
           (response as? HTTPURLResponse)?.statusCode == 200 {
          image = NSImage(data: data)
        }
      }
      entry.loading = false
      guard let image else { entry.failedAt = self?.now() ?? Date(); return }
      await Self.publish(image, into: entry)
    }
  }

  /// One lookup on this Mac: a file, else `offlineLoader` (the favicon cache's memory and disk). Nothing is marked failed,
  /// so the same icon still loads where the network is allowed.
  private func loadOffline(_ url: URL, into entry: Entry) {
    guard !entry.triedOffline, mayLoad(entry) else { return }
    entry.triedOffline = true
    entry.loading = true
    Task { @MainActor [weak self] in
      var image = url.isFileURL ? NSImage(contentsOf: url) : nil
      if image == nil { image = await self?.offlineLoader?(url) }
      entry.loading = false
      guard let image else { return }
      await Self.publish(image, into: entry)
    }
  }

  /// Publishes a loaded image together with its accent when a highlight colour needs it.
  private static func publish(_ image: NSImage, into entry: Entry) async {
    if entry.wantsAccent, let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
      let accent = await Self.accent(of: cgImage)
      if entry.image == nil { entry.accent = .some(accent.map { Color(rgba: $0) }) }
    }
    if entry.image == nil { entry.image = image }
  }
}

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
