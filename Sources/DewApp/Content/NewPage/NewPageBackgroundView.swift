import AppKit
import DewCore
import SwiftUI

/// New page / empty workspace background: today's macOS desktop picture (deterministic pick by day of year,
/// `DailyWallpaper`), `scaledToFill`, black behind it; a dark gradient shows while loading or if none is found.
/// Feeds the sampled key colours into `Palette` (magic theme) while visible.
struct NewPageBackgroundView: View {
  @Environment(AppState.self) private var app
  @State private var image: CGImage?

  var body: some View {
    ZStack {
      Color.black
      if let image {
        Image(decorative: image, scale: 1)
          .resizable()
          .aspectRatio(contentMode: .fill)
          .transition(.opacity)
      } else {
        LinearGradient(colors: [Color(white: 0.05), Color(white: 0.16)], startPoint: .top, endPoint: .bottom)
      }
    }
    .clipped()
    .ignoresSafeArea()
    .animationWrapper(.easeInOut(duration: 0.3), value: image == nil)
    .task { await loadWallpaper() }
    .onAppear { app.palette.showsWallpaper = true }
    .onDisappear { app.palette.showsWallpaper = false }
    .accessibilityIdentifier("content.newPageBackground")
  }

  private func loadWallpaper() async {
    guard let result = await WallpaperCache.shared.loadToday() else { return }
    image = result.image
    app.palette.apply(wallpaper: result.colors)
  }
}

/// Loads and key-colours today's wallpaper off the main actor, once per day (cached by the picked URL).
actor WallpaperCache {
  static let shared = WallpaperCache()

  private var cached: (url: URL, image: CGImage, colors: WallpaperColors)?

  /// Directory scan, decode and `KeyColorExtraction` all happen on this actor's own executor.
  func loadToday(on date: Date = Date()) -> (image: CGImage, colors: WallpaperColors)? {
    let candidates = DailyWallpaper.candidates()
    guard let url = DailyWallpaper.pick(from: candidates, on: date) else { return nil }
    if let cached, cached.url == url { return (cached.image, cached.colors) }
    guard let nsImage = NSImage(contentsOf: url),
          let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    let colors = KeyColorExtraction.colors(of: cgImage)
    cached = (url, cgImage, colors)
    return (cgImage, colors)
  }
}
