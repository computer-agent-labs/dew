import AppKit

/// SwiftUI lays every view out on whole device pixels: a frame's origin goes to the nearest pixel, a half going down the
/// screen and to the right (a 15 pt favicon centred in a 40 pt row lands 13 pt down, not 12.5). Core Animation draws a
/// layer at a half-pixel origin a pixel short (up), and blurs a picture's edges over two pixels. The twin rounds the
/// frames it centres the way SwiftUI does, in a flipped (top-left) view's space. Pixel sweep, 19 Nov 2026: a favicon, the
/// New Page ＋ and the workspace title's icon each sat 1 px higher than today's at 1x; the new-workspace ＋ was blurred.
enum TwinPixel {
  /// `value` on the nearest pixel at `scale`, a half going up (SwiftUI's rounding).
  static func round(_ value: CGFloat, scale: CGFloat) -> CGFloat {
    (value * scale).rounded(.toNearestOrAwayFromZero) / scale
  }

  /// `rect` moved so its origin is on a pixel (its size kept), as SwiftUI places a view.
  static func origin(_ rect: CGRect, scale: CGFloat) -> CGRect {
    CGRect(x: round(rect.minX, scale: scale), y: round(rect.minY, scale: scale), width: rect.width, height: rect.height)
  }

  /// `size` centred on `center`, its origin on a pixel.
  static func centred(_ size: CGSize, on center: CGPoint, scale: CGFloat) -> CGRect {
    origin(CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height), scale: scale)
  }

  /// SwiftUI's frame for a thin shape: both of its edges on pixels, so a 0.5 pt line has no height at 1x (it isn't drawn)
  /// and one pixel at 2x. Rounded in `layer`'s window space (the root layer's), back in `superlayer`'s; nil when it
  /// rounds to nothing.
  static func edges(_ rect: CGRect, in superlayer: CALayer?, scale: CGFloat) -> CGRect? {
    var root = superlayer
    while let up = root?.superlayer { root = up }
    guard let superlayer, let root else {
      let top = round(rect.minY, scale: scale), bottom = round(rect.maxY, scale: scale)
      return bottom > top ? CGRect(x: rect.minX, y: top, width: rect.width, height: bottom - top) : nil
    }
    let r = superlayer.convert(rect, to: root)
    let top = round(r.minY, scale: scale), bottom = round(r.maxY, scale: scale)
    guard bottom > top else { return nil }
    let back = root.convert(CGRect(x: r.minX, y: top, width: r.width, height: bottom - top), to: superlayer)
    return CGRect(x: rect.minX, y: back.minY, width: rect.width, height: back.height)
  }
}

/// A fill in a colour outside sRGB (the brand's Display P3 swatches: raspberry, mandarin, fig, and the accents made from
/// them) at less than full opacity, drawn as today's SwiftUI draws it. SwiftUI blends such a colour unclamped (its red
/// past 1 in extended sRGB, so raspberry at 25 % on the sidebar's frame is 255 red, not 249); a layer's
/// `backgroundColor` or a shape layer's fill is clamped to sRGB before it's blended. A picture in extended-range floats
/// blends as SwiftUI does (measured, 19 Nov 2026: layer colour 249, SwiftUI 255, float picture 255).
///
/// The picture is a 9-slice of the rounded rectangle (its corners whole, its middle stretched), so the layer's frame can
/// still move and animate. A colour inside sRGB keeps the plain `backgroundColor`, as before.
@MainActor
enum TwinWideFill {
  private struct Key: Hashable {
    let r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat, radius: CGFloat, continuous: Bool, scale: CGFloat
  }
  private static var pictures: [Key: CGImage] = [:]
  private static let extended = CGColorSpace(name: CGColorSpace.extendedSRGB)!

  /// `color` in extended sRGB when it's translucent and outside sRGB, else nil.
  static func wide(_ color: CGColor) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)? {
    guard color.alpha < 1, color.alpha > 0,
          let c = color.converted(to: extended, intent: .defaultIntent, options: nil), let p = c.components, p.count >= 4 else { return nil }
    let outside = p[0..<3].contains { $0 > 1.0005 || $0 < -0.0005 }
    return outside ? (p[0], p[1], p[2], p[3]) : nil
  }

  /// `layer` filled with `color`, corners `radius` (continuous or circular); its own `cornerRadius` is left as it is.
  static func apply(_ color: CGColor, to layer: CALayer, radius: CGFloat, continuous: Bool, scale: CGFloat) {
    guard let w = wide(color) else {
      if layer.contents != nil { layer.contents = nil }
      if layer.backgroundColor != color { layer.backgroundColor = color }
      return
    }
    let key = Key(r: w.r, g: w.g, b: w.b, a: w.a, radius: radius, continuous: continuous, scale: scale)
    let image: CGImage
    if let kept = pictures[key] {
      image = kept
    } else {
      guard let made = picture(w, radius: radius, continuous: continuous, scale: scale) else {
        layer.backgroundColor = color
        return
      }
      if pictures.count > 64 { pictures.removeAll() }
      pictures[key] = made
      image = made
    }
    layer.backgroundColor = nil
    if (layer.contents as AnyObject?) !== image { layer.contents = image }
    layer.contentsScale = scale
    let side = CGFloat(image.width)
    // The middle pixel stretches; the corners keep their size.
    layer.contentsCenter = CGRect(x: (side / 2 - 0.5) / side, y: (side / 2 - 0.5) / side, width: 1 / side, height: 1 / side)
  }

  private static func picture(_ c: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat), radius: CGFloat, continuous: Bool,
                              scale: CGFloat) -> CGImage? {
    // A continuous corner reaches about 1.53 × its radius along each edge: room for two of them and a middle pixel.
    let reach = ceil(radius * (continuous ? 1.6 : 1) * scale)
    let side = Int(2 * reach + 1)
    guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 16, bytesPerRow: 0, space: extended,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
                                | CGBitmapInfo.byteOrder16Little.rawValue) else { return nil }
    ctx.scaleBy(x: scale, y: scale)
    let size = CGFloat(side) / scale
    let rect = CGRect(x: 0, y: 0, width: size, height: size)
    let path = continuous ? TwinShapes.continuous(rect, radius: radius) : CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.setFillColor(CGColor(colorSpace: extended, components: [c.r, c.g, c.b, c.a]) ?? CGColor(gray: 0, alpha: 0))
    ctx.addPath(path)
    ctx.fillPath()
    return ctx.makeImage()
  }
}
