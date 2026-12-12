import AppKit
import DewCore

/// The Dew mark, for layers: the app icon picked in Settings › App icon without its tile, `points` across, in the Light
/// or Dark look of the surface it's drawn on (`DewImage.markName`: the small picture up to 24 pt, else the big one),
/// drawn into the whole square at high interpolation. Drawn once per icon, size, appearance and scale.
@MainActor
enum DewMarkImage {
  private struct Key: Hashable {
    var name: String
    var points: CGFloat
    var dark: Bool
    var monochrome: Bool
    var scale: CGFloat
  }

  private static var cache: [Key: CGImage] = [:]

  /// The pick in Dew's own windows: `AppIconController.shared.choice` (observed by a reader that reads this).
  static var pick: String { AppIconController.shared.choice.rawValue }

  /// The mark of `icon` (`pick` by default) `points` across, at `scale`, in `appearance`'s Light or Dark look.
  static func image(points: CGFloat, icon: String = pick, monochrome: Bool = false, appearance: NSAppearance, scale: CGFloat) -> CGImage? {
    let name = DewImage.markName(icon, points: points)
    let dark = ColorMath.isDark(appearance)
    let key = Key(name: name, points: points, dark: dark, monochrome: monochrome, scale: scale)
    if let hit = cache[key] { return hit }
    guard let source = DewImage.nsImage(named: name), points > 0 else { return nil }
    let pixels = Int((points * scale).rounded())
    // Draw the inactive chat mark in gray once, keeping the art’s shading and alpha.
    let profile = monochrome ? CGColorSpace.genericGrayGamma2_2 : CGColorSpace.sRGB
    guard let space = CGColorSpace(name: profile),
          let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.interpolationQuality = .high
    let drawing = NSAppearance(named: dark ? .darkAqua : .aqua) ?? appearance
    drawing.performAsCurrentDrawingAppearance {
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
      source.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels), from: .zero, operation: .sourceOver, fraction: 1,
                  respectFlipped: true, hints: [.interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)])
      NSGraphicsContext.restoreGraphicsState()
    }
    guard let image = context.makeImage() else { return nil }
    if cache.count >= 64 { cache.removeAll() }
    cache[key] = image
    return image
  }
}
