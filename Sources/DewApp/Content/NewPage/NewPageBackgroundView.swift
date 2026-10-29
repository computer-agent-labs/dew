import AppKit
import ImageIO
import DewCore
import SwiftUI
import Synchronization

/// New page / empty workspace background: today's macOS desktop picture (deterministic pick by day of year,
/// `DailyWallpaper`), `scaledToFill`, black behind it.
/// The wallpaper is decoded while a new-page background is on screen (and at launch when the first window shows one,
/// `WallpaperCache.prewarm`), so a new page normally shows it in its first frame; after a long absence it fades in over
/// black once decoded (~0.2 s). A dark gradient shows only when there is no wallpaper at all. Feeds the key colours into
/// `Palette` (magic theme) while visible.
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
      WallpaperCache.backgroundAppeared()
      app.palette.showsWallpaper = true
      if let colors = WallpaperCache.ready?.colors { app.palette.apply(wallpaper: colors) }
    }
    .onDisappear {
      app.palette.showsWallpaper = false
      WallpaperCache.backgroundDisappeared()
    }
    .accessibilityIdentifier("content.newPageBackground")
  }

  private func loadWallpaper() async {
    guard let decoded = await WallpaperCache.image() else { unavailable = true; return }
    if image !== decoded.image { image = decoded.image }
    app.palette.apply(wallpaper: await WallpaperCache.colors(of: decoded))
  }
}

/// A new page (or an empty workspace) in incognito, "Quiet" (pick, 2026-10-12;
/// new page B): plain ink with a faint hat and glasses and one line, under Lazy Search, which opens with it (⇧W's
/// command, New Page). Nothing is loaded for it: no wallpaper, and the palette takes no colours from one. From macOS 26
/// the ink is glass, filled like the incognito frame (2026-10-29).
struct IncognitoNewPageView: View {
  static let text = "Nothing here is saved. Websites and your network can still see what you visit."

  var body: some View {
    ZStack {
      if LiquidGlass.isAvailable {
        FrameGlass(fill: InkGlass.newPage, shape: Rectangle(), fillOpacity: InkGlass.glassFillOpacity)
      } else {
        InkGlass.newPage
      }
      // The mockup's 200 pt symbol at 7 %, a little above the middle (the 24-point grid's −62 %).
      DewImage.symbol(.incognito)
        .font(.system(size: 194))
        .foregroundStyle(InkGlass.text.opacity(0.07))
        .offset(y: -24)
        .accessibilityHidden(true)
      Text(Self.text)
        .font(.system(size: 12.5))
        .foregroundStyle(InkGlass.mutedText)
        .multilineTextAlignment(.center)
        .lineSpacing(3)
        .frame(maxWidth: 380)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 70)
    }
    .clipped()
    .accessibilityIdentifier("content.incognitoNewPage")
  }
}

/// Today's wallpaper for new pages / empty workspaces, decoded off the main actor.
///
/// Memory (an unconditional launch prewarm cost the main process ~510 MB): the display image is
/// decoded only while a new-page background is on screen, or at launch when the first window shows one, and released
/// `releaseDelay` after the last one goes away. It is an ImageIO thumbnail at the size `scaledToFill` can show on the
/// attached screens, at most `maxLongEdge` (3024² × 4 B ≈ 37 MB on a 14" MacBook Pro), plus ImageIO's HEVC decoder
/// buffers for ~2 s after a decode. Key colours are extracted from that image once per wallpaper file through Core
/// Image software contexts that live only for the extraction (`KeyColorExtraction.Renderer.scopedSoftware`: ~50 MB for
/// ~0.2 s; the shared Metal contexts kept ~360 MB of caches for the process lifetime). Same input and filters, so the
/// same colours; a small copy would be cheaper but k-means then picks different neutrals for some wallpapers. The
/// colours (a few bytes) are kept for the process lifetime. The latest result is also readable synchronously (`ready`)
/// so a new page can show it in its first frame.
actor WallpaperCache {
  static let shared = WallpaperCache()

  /// How long the display image outlives the last visible new-page background (quick workspace / tab flips reuse it).
  static let releaseDelay: Duration = .seconds(20)
  /// Largest long edge decoded (a 6K display would otherwise need the full 6016² picture, 144 MB).
  static let maxLongEdge: CGFloat = 3840

  struct Decoded: Sendable {
    let url: URL
    let image: CGImage
  }

  struct Ready: Sendable {
    let url: URL
    var image: CGImage?
    var colors: WallpaperColors?
  }

  private static let latest = Mutex<Ready?>(nil)
  /// The last decoded wallpaper (nil image once released) and its colours once extracted, readable from any thread.
  static var ready: Ready? { latest.withLock { $0 } }

  private var decoded: Decoded?
  private var lastUse = ContinuousClock.now
  private var extracted: (url: URL, colors: WallpaperColors)?

  // MARK: Visibility (main actor)

  @MainActor private static var visibleCount = 0
  @MainActor private static var releaseTask: Task<Void, Never>?

  @MainActor static func backgroundAppeared() {
    visibleCount += 1
    releaseTask?.cancel()
    releaseTask = nil
  }

  @MainActor static func backgroundDisappeared() {
    visibleCount = max(0, visibleCount - 1)
    scheduleReleaseIfIdle()
  }

  @MainActor private static func scheduleReleaseIfIdle() {
    guard visibleCount == 0 else { return }
    releaseTask?.cancel()
    releaseTask = Task { @MainActor in
      try? await Task.sleep(for: releaseDelay)
      guard !Task.isCancelled, visibleCount == 0 else { return }
      await shared.releaseImage(unusedFor: releaseDelay)
    }
  }

  // MARK: Loading

  /// Launch: when the first window shows a new page / empty workspace, start decoding right away (off the main actor,
  /// while the window is built). Released like any other use if no background ends up showing it.
  @MainActor static func prewarm() {
    let screens = screenPixelSizes()
    Task { @MainActor in
      if let decoded = await shared.decode(on: Date(), screens: screens) { _ = await shared.extract(decoded) }
      scheduleReleaseIfIdle()
    }
  }

  /// Today's wallpaper image, decoded on first use (or when the day's pick changed or it was released); nil when there
  /// is none.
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
    lastUse = .now
    guard let url = DailyWallpaper.pick(from: DailyWallpaper.candidates(), on: date) else { return nil }
    if let decoded, decoded.url == url { return decoded }
    decoded = nil
    guard let image = Self.decodeForScreens(url, screens: screens) else { return nil }
    let result = Decoded(url: url, image: image)
    decoded = result
    let colors = extracted?.url == url ? extracted?.colors : nil
    Self.latest.withLock { $0 = Ready(url: url, image: image, colors: colors) }
    return result
  }

  /// `url` decoded through ImageIO's thumbnail path at the size `scaledToFill` can show on `screens` (capped at
  /// `maxLongEdge`), not a full decode. Also used by onboarding's wallpaper.
  nonisolated static func decodeForScreens(_ url: URL, screens: [CGSize]) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let index = CGImageSourceGetPrimaryImageIndex(source)
    let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
    let size = CGSize(width: (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0,
                      height: (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0)
    let longEdge = DailyWallpaper.decodeLongEdge(image: size, screens: screens, cap: maxLongEdge)
    var options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                    kCGImageSourceCreateThumbnailWithTransform: true,
                                    kCGImageSourceShouldCacheImmediately: true]
    if longEdge > 0 { options[kCGImageSourceThumbnailMaxPixelSize] = longEdge }
    return CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
  }

  /// Pixel sizes of the attached screens (the decode target).
  @MainActor static var screenSizes: [CGSize] { screenPixelSizes() }

  private func extract(_ decoded: Decoded) -> WallpaperColors {
    if let extracted, extracted.url == decoded.url { return extracted.colors }
    let colors = KeyColorExtraction.colors(of: decoded.image, renderer: .scopedSoftware)
    extracted = (decoded.url, colors)
    Self.latest.withLock { if $0?.url == decoded.url { $0?.colors = colors } }
    return colors
  }

  /// Drops the display image unless something used it within `interval` (a background that appeared meanwhile).
  private func releaseImage(unusedFor interval: Duration) {
    guard decoded != nil, ContinuousClock.now - lastUse >= interval else { return }
    decoded = nil
    Self.latest.withLock { $0?.image = nil }
  }
}
