import AppKit
import ImageIO
import DewCore
import SwiftUI
import Synchronization

/// New page / empty workspace background: today's macOS desktop picture (deterministic pick by day of year,
/// `DailyWallpaper`), `scaledToFill`, black behind it.
/// The wallpaper is decoded at launch (`WallpaperCache.prewarm`), so a new page normally shows it in its first frame;
/// a dark gradient shows only when there is no wallpaper at all. Feeds the key colours into `Palette` (magic theme)
/// while visible.
struct NewPageBackgroundView: View {
  @Environment(AppState.self) private var app
  @State private var image: CGImage? = WallpaperCache.ready?.image
  @State private var unavailable = false

  var body: some View {
    ZStack {
      Color.black
      if let image {
        Image(decorative: image, scale: 1)
          .resizable()
          .aspectRatio(contentMode: .fill)
          .transition(.opacity)
      } else if unavailable {
        LinearGradient(colors: [Color(white: 0.05), Color(white: 0.16)], startPoint: .top, endPoint: .bottom)
      }
    }
    .clipped()
    .ignoresSafeArea()
    .animationWrapper(.easeInOut(duration: 0.3), value: image == nil)
    .task { await loadWallpaper() }
    .onAppear {
      app.palette.showsWallpaper = true
      if let colors = WallpaperCache.ready?.colors { app.palette.apply(wallpaper: colors) }
    }
    .onDisappear { app.palette.showsWallpaper = false }
    .accessibilityIdentifier("content.newPageBackground")
  }

  private func loadWallpaper() async {
    guard let decoded = await WallpaperCache.image() else { unavailable = true; return }
    if image !== decoded.image { image = decoded.image }
    app.palette.apply(wallpaper: await WallpaperCache.colors(of: decoded))
  }
}

/// Today's wallpaper, decoded and key-coloured off the main actor once per picked file. The image is published as soon
/// as it is decoded, before the (slower) key-colour extraction. Decoding goes through ImageIO's thumbnail path at the
/// size `scaledToFill` can show on the attached screens (`DailyWallpaper.decodeLongEdge`), not a full decode of the
/// 6016² HEIC (≈75 ms instead of ≈275 ms). The latest result is also kept behind a lock (`ready`) so a new page can
/// show it in its first frame.
actor WallpaperCache {
  static let shared = WallpaperCache()

  struct Decoded: Sendable {
    let url: URL
    let image: CGImage
  }

  struct Ready: Sendable {
    let url: URL
    let image: CGImage
    var colors: WallpaperColors?
  }

  private static let latest = Mutex<Ready?>(nil)
  /// The last decoded wallpaper (and its colours once extracted), readable synchronously from any thread.
  static var ready: Ready? { latest.withLock { $0 } }

  private var decoded: Decoded?
  private var extracted: (url: URL, colors: WallpaperColors)?

  /// Starts decoding today's wallpaper and extracting its key colours in the background right away (app launch, while
  /// the main actor builds the window).
  @MainActor static func prewarm() {
    let screens = screenPixelSizes()
    Task.detached(priority: .userInitiated) {
      guard let decoded = await shared.decode(on: Date(), screens: screens) else { return }
      _ = await shared.extract(decoded)
    }
  }

  /// Today's wallpaper image, decoded on first use (or when the day's pick changed); nil when there is none.
  @MainActor static func image(on date: Date = Date()) async -> Decoded? {
    await shared.decode(on: date, screens: screenPixelSizes())
  }

  /// Key colours of a decoded wallpaper (extracted once per file).
  static func colors(of decoded: Decoded) async -> WallpaperColors {
    await shared.extract(decoded)
  }

  @MainActor private static func screenPixelSizes() -> [CGSize] {
    NSScreen.screens.map { CGSize(width: $0.frame.width * $0.backingScaleFactor, height: $0.frame.height * $0.backingScaleFactor) }
  }

  private func decode(on date: Date, screens: [CGSize]) -> Decoded? {
    guard let url = DailyWallpaper.pick(from: DailyWallpaper.candidates(), on: date) else { return nil }
    if let decoded, decoded.url == url { return decoded }
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let index = CGImageSourceGetPrimaryImageIndex(source)
    let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
    let size = CGSize(width: (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0,
                      height: (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0)
    let longEdge = DailyWallpaper.decodeLongEdge(image: size, screens: screens)
    var options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                    kCGImageSourceCreateThumbnailWithTransform: true,
                                    kCGImageSourceShouldCacheImmediately: true]
    if longEdge > 0 { options[kCGImageSourceThumbnailMaxPixelSize] = longEdge }
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else { return nil }
    let result = Decoded(url: url, image: image)
    decoded = result
    Self.latest.withLock { $0 = Ready(url: url, image: image) }
    return result
  }

  private func extract(_ decoded: Decoded) -> WallpaperColors {
    if let extracted, extracted.url == decoded.url { return extracted.colors }
    let colors = KeyColorExtraction.colors(of: decoded.image)
    extracted = (decoded.url, colors)
    Self.latest.withLock { if $0?.url == decoded.url { $0?.colors = colors } }
    return colors
  }
}
