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
