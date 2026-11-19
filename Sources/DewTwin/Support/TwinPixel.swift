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

  /// SwiftUI's frame for a thin shape in `view` (`rect` in its coordinates): both edges on whole window pixels, rounded
  /// where SwiftUI would have the shape, before any pixel snap a list cell gave its row (`TwinPixelSnapped`): a row under
  /// a section label starts on a half point in both apps; the twin's cell moves its content to the pixel, SwiftUI rounds
  /// each view on its own (a 1.5 pt line there is one pixel, not two). nil when it rounds to nothing.
  @MainActor
  static func swiftUIEdges(_ rect: CGRect, in view: NSView) -> CGRect? {
    guard let window = view.window, let height = window.contentView?.bounds.height else {
      let top = round(rect.minY, scale: 2), bottom = round(rect.maxY, scale: 2)
      return bottom > top ? CGRect(x: rect.minX, y: top, width: rect.width, height: bottom - top) : nil
    }
    let scale = window.backingScaleFactor
    let snap = cellSnap(of: view)
    // Window y from the top of the content.
    func fromTop(_ y: CGFloat) -> CGFloat { height - view.convert(NSPoint(x: 0, y: y), to: nil).y }
    func back(_ t: CGFloat) -> CGFloat { view.convert(NSPoint(x: 0, y: height - t), from: nil).y }
    let a = fromTop(rect.minY), b = fromTop(rect.maxY)
    let top = round(min(a, b) - snap, scale: scale), bottom = round(max(a, b) - snap, scale: scale)
    guard bottom > top else { return nil }
    let y0 = back(top), y1 = back(bottom)
    return CGRect(x: rect.minX, y: min(y0, y1), width: rect.width, height: abs(y1 - y0))
  }
}

extension TwinPixel {
  /// How far the list cells around `view` moved their content down to a whole pixel (`TwinPixelSnapped`), in points.
  /// SwiftUI rounds a view's frame (text, icons) but draws a shape's path where it falls: a row's pill, its emboss and a
  /// drag's dashed outline take this back (the outline sat a pixel low after the cell's snap).
  @MainActor
  static func cellSnap(of view: NSView) -> CGFloat {
    var snap: CGFloat = 0
    var up: NSView? = view
    while let v = up {
      if let snapped = v as? TwinPixelSnapped { snap += snapped.pixelSnap }
      up = v.superview
    }
    return snap
  }
}

/// A view that moved its content down to the next whole window pixel (`HostingCellView`): by how much, in points.
@MainActor
protocol TwinPixelSnapped: NSView {
  var pixelSnap: CGFloat { get }
}
