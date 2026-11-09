import CoreGraphics
import SwiftUI

/// What fills the window's frame: the palette's frame colour, or the Custom theme's gradient (from the top, leaning
/// right), with the theme's grain over it. The shell's `FrameBackground` draws it (inside the glass
/// on macOS 26), and so do the theme picker's previews, so they can't drift apart.
public struct ThemeFrameFill: View {
  @Environment(Palette.self) private var palette

  /// Mostly top to bottom, leaning right (most of the frame you see is the sidebar's column, so a
  /// corner-to-corner diagonal barely changed down it).
  public static let start = UnitPoint(x: 0, y: 0)
  public static let end = UnitPoint(x: 0.5, y: 1)

  public init() {}

  public var body: some View {
    ZStack {
      if let stops = palette.frameGradient {
        LinearGradient(colors: stops, startPoint: Self.start, endPoint: Self.end)
      } else {
        palette.background
      }
      if palette.frameGrain > 0 {
        ThemeGrain().opacity(palette.frameGrain)
      }
    }
  }
}

/// Film grain: a tiled square of fine light and dark specks (fixed seed, so it never shimmers between redraws).
public struct ThemeGrain: View {
  public init() {}

  public var body: some View {
    if let tile = Self.tile {
      Image(decorative: tile, scale: 2)
        .resizable(resizingMode: .tile)
        .allowsHitTesting(false)
    }
  }

  /// 192 × 192 px (96 pt at 2×): each pixel white or black at a low, random alpha.
  nonisolated(unsafe) static let tile: CGImage? = {
    let side = 192
    var bytes = [UInt8](repeating: 0, count: side * side * 4)
    var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
    func next() -> UInt64 {
      seed ^= seed << 13
      seed ^= seed >> 7
      seed ^= seed << 17
      return seed
    }
    for i in 0..<(side * side) {
      let r = next()
      let white = r & 1 == 0
      let alpha = UInt8((r >> 8) % 70)  // up to ~27 %
      // Premultiplied RGBA.
      let value: UInt8 = white ? alpha : 0
      bytes[i * 4] = value
      bytes[i * 4 + 1] = value
      bytes[i * 4 + 2] = value
      bytes[i * 4 + 3] = alpha
    }
    guard let provider = CGDataProvider(data: Data(bytes) as CFData),
          let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: space,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
                   decode: nil, shouldInterpolate: false, intent: .defaultIntent)
  }()
}
