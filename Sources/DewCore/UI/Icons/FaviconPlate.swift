import AppKit
import SwiftUI

/// A site icon drawn in one dark or light colour on a see-through background (a black checklist, GitHub's cat): it
/// vanishes on a surface of its own lightness. Colourful icons and icons with a background of their own are left alone;
/// such a one-colour icon gets a faint plate behind it where it doesn't reach 3:1 on the surface (`FaviconPlate`).
public struct FaviconInk: Equatable, Sendable {
  /// WCAG relative luminance of the icon's opaque pixels, averaged.
  public let luminance: Double

  /// The icon's ink, measured once per image (memoised); nil for a colourful icon or one with its own background.
  public static func of(_ image: NSImage) -> FaviconInk? {
    if let hit = cache.object(forKey: image) { return hit.ink }
    let ink = measure(image)
    cache.setObject(Box(ink), forKey: image)
    return ink
  }

  /// The plate behind the icon on a dark or light surface: none where the icon reads (3:1), else white under a dark
  /// icon, black under a light one.
  public func plate(onDark: Bool) -> Color? {
    let surface = onDark ? 0.03 : 0.85
    let contrast = (max(luminance, surface) + 0.05) / (min(luminance, surface) + 0.05)
    guard contrast < Contrast.icon else { return nil }
    return luminance < 0.18 ? Color.white.opacity(0.8) : Color.black.opacity(0.7)
  }

  /// Draws the image at 32 × 32 and looks at its pixels: at least a fifth see-through, under a tenth of the opaque ones
  /// coloured (channel spread over 0.2) or more than 15 L* from their mean lightness (one ink: a black badge with white
  /// or grey letters has a background of its own). Anti-aliased edges, un-premultiplied, keep their ink's lightness.
  static func measure(_ image: NSImage) -> FaviconInk? {
    let side = 32
    guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
          let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
    guard let data = context.data else { return nil }
    let pixels = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
    var clear = 0, colourful = 0
    var luminances: [Double] = [], lightnesses: [Double] = []
    for i in 0..<(side * side) {
      let alpha = Double(pixels[i * 4 + 3]) / 255
      if alpha < 0.1 { clear += 1; continue }
      guard alpha >= 0.5 else { continue }
      // Premultiplied: back to the colour itself.
      let r = Double(pixels[i * 4]) / 255 / alpha, g = Double(pixels[i * 4 + 1]) / 255 / alpha, b = Double(pixels[i * 4 + 2]) / 255 / alpha
      if max(r, g, b) - min(r, g, b) > 0.2 { colourful += 1 }
      let colour = RGBA(r: r, g: g, b: b)
      luminances.append(colour.relativeLuminance)
      lightnesses.append(colour.lab.l)
    }
    let opaque = Double(luminances.count)
    guard opaque > 0, Double(clear) >= Double(side * side) / 5, Double(colourful) < opaque / 10 else { return nil }
    let meanLightness = lightnesses.reduce(0, +) / opaque
    guard Double(lightnesses.filter { abs($0 - meanLightness) > 15 }.count) < opaque / 10 else { return nil }
    return FaviconInk(luminance: luminances.reduce(0, +) / opaque)
  }

  private final class Box {
    let ink: FaviconInk?
    init(_ ink: FaviconInk?) { self.ink = ink }
  }

  nonisolated(unsafe) private static let cache: NSCache<NSImage, Box> = {
    let cache = NSCache<NSImage, Box>()
    cache.countLimit = 1000
    return cache
  }()
}

/// A faint plate behind a one-colour site icon that doesn't read on the surface it's on (`FaviconInk`); the surface's
/// lightness is the appearance the icon is drawn in (the sidebar's, the toolbar band's, the panel's).
public struct FaviconPlate: ViewModifier {
  let image: NSImage
  let cornerRadius: CGFloat
  @Environment(\.colorScheme) private var colorScheme

  public init(image: NSImage, cornerRadius: CGFloat) {
    self.image = image
    self.cornerRadius = cornerRadius
  }

  public func body(content: Content) -> some View {
    content.background {
      if let plate = FaviconInk.of(image)?.plate(onDark: colorScheme == .dark) {
        RoundedRectangle(cornerRadius: cornerRadius + 1.5, style: .continuous)
          .fill(plate)
          .padding(-1.5)
      }
    }
  }
}
