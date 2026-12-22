import AppKit
import DewCore

/// Dew's mark carved into the New Page, over its search: the app icon's sun and wave as one color pressed into the
/// paper. The wave fades out below, as the icon's glass does. Every app icon choice has this same shape, so the pick
/// doesn't change it.
///
/// The dithered picture lies under it and the mark is cut through its dots: inside the mark is the picture's own tone, blurred
/// smooth (`Floor`), never a dot, and the line of paper between the sun and the wave is smooth too.
///
/// The edges are the concave recipe's (`CardSlice`): a soft shadow just inside the top and left (a 3 pt line, blurred
/// 1.6, 0.6 right and 1.1 down) and a thin light inside the bottom. A still picture, drawn once per size, appearance,
/// scale and floor.
// Design exception G5: the recipe fills a well with the frame's highlight, which vanishes on a near-white picture with
// no well round it; the mark takes a light black instead, so it reads as pressed in and stays quiet.
@MainActor
enum CarvedMark {
  private struct Key: Hashable {
    var side: CGFloat
    var dark: Bool
    var scale: CGFloat
    var floor: Floor?
  }

  /// The picture's tone under the mark, without its dots: a few colors across and down, blended into each other as it's
  /// drawn. It reaches past the mark on every side, so the blend never meets its own edge inside the mark.
  struct Floor: Hashable {
    fileprivate static let count = 6
    /// Where it lies, in fractions of the mark's side.
    fileprivate static let reach = CGRect(x: -0.25, y: -0.25, width: 1.5, height: 1.5)
    /// RGBX, 8 bits a channel, rows top to bottom.
    private var pixels: [UInt8] = []

    /// The floor for a mark at `frame` on `art`, which fills `box` (both in the same space, y down).
    init(_ art: BackdropArt, box: CGRect, under frame: CGRect) {
      for row in 0..<Self.count {
        for column in 0..<Self.count {
          let x = Self.reach.minX + (CGFloat(column) + 0.5) / CGFloat(Self.count) * Self.reach.width
          let y = Self.reach.minY + (CGFloat(row) + 0.5) / CGFloat(Self.count) * Self.reach.height
          let c = art.softColor(at: CGPoint(x: frame.minX + x * frame.width - box.minX, y: frame.minY + y * frame.height - box.minY),
                                in: box.size)
          pixels += [c.r, c.g, c.b].map { UInt8(min(255, max(0, ($0 * 255).rounded()))) } + [255]
        }
      }
    }

    fileprivate var image: CGImage? {
      guard let space = CGColorSpace(name: CGColorSpace.sRGB), let data = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
      return CGImage(width: Self.count, height: Self.count, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: Self.count * 4,
                     space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: data,
                     decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
  }

  private static var kept: [Key: CGImage] = [:]

  /// The mark `side` points across at `scale`, for a light or a dark picture, on the picture's `floor` (nil on a gradient,
  /// which has no dots to cut through).
  static func image(side: CGFloat, dark: Bool, scale: CGFloat, floor: Floor?) -> CGImage? {
    let key = Key(side: side, dark: dark, scale: scale, floor: floor)
    if let hit = kept[key] { return hit }
    guard let image = draw(side: side, dark: dark, scale: scale, floor: floor?.image) else { return nil }
    if kept.count >= 8 { kept.removeAll() }
    kept[key] = image
    return image
  }

  // MARK: The shape, in the app icon's own 1024 grid (y down)

  /// The art's box: the sun and the wave together, square.
  private static let box = CGRect(x: 270, y: 281, width: 484, height: 484)
  private static let sunCenter = CGPoint(x: 511.5, y: 500.4)
  private static let sunRadius: CGFloat = 217.3
  /// The line of paper left standing between the sun and the wave.
  private static let ridge: CGFloat = 20
  /// Where the wave starts to fade, and where it's gone.
  private static let fade: (from: CGFloat, to: CGFloat) = (600, 762)
  /// The wave's smooth floor holds longer than its shade, so the dots come back only where the carve is nearly gone.
  private static let floorFade: (from: CGFloat, to: CGFloat) = (700, 762)
  /// How far in from each side the wave fades.
  private static let sideFade: CGFloat = 26

  /// The wave's top edge from the art's left to its right, moved down by `dy`.
  private static func addWave(to path: CGMutablePath, dy: CGFloat) {
    path.addLine(to: CGPoint(x: 262, y: 548 + dy))
    path.addCurve(to: CGPoint(x: 526, y: 565 + dy), control1: CGPoint(x: 345, y: 520 + dy), control2: CGPoint(x: 435, y: 531 + dy))
    path.addCurve(to: CGPoint(x: 762, y: 605 + dy), control1: CGPoint(x: 606, y: 595 + dy), control2: CGPoint(x: 680, y: 613 + dy))
  }

  /// The sun, above the ridge.
  private static var sun: CGPath { disc(downTo: -ridge * 0.7) }

  /// The sun and the ridge under it, reaching a little under the wave's edge so no dots show along it.
  private static var sunAndRidge: CGPath { disc(downTo: ridge * 0.6) }

  /// The sun's disc over the wave's top edge moved down by `dy`.
  private static func disc(downTo dy: CGFloat) -> CGPath {
    let disc = CGPath(ellipseIn: CGRect(x: sunCenter.x - sunRadius, y: sunCenter.y - sunRadius, width: 2 * sunRadius,
                                        height: 2 * sunRadius), transform: nil)
    let over = CGMutablePath()
    over.move(to: CGPoint(x: 262, y: 200))
    addWave(to: over, dy: dy)
    over.addLine(to: CGPoint(x: 762, y: 200))
    over.closeSubpath()
    return disc.intersection(over)
  }

  /// The wave, under the ridge.
  private static var wave: CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 262, y: 800))
    addWave(to: path, dy: ridge * 0.3)
    path.addLine(to: CGPoint(x: 762, y: 800))
    path.closeSubpath()
    return path
  }

  // MARK: Drawing

  private static func draw(side: CGFloat, dark: Bool, scale: CGFloat, floor: CGImage?) -> CGImage? {
    let pixels = Int((side * scale).rounded())
    guard pixels > 0, let ground = context(pixels), let under = context(pixels), let whole = context(pixels) else { return nil }
    // The grid to pixels, top down.
    let unit = CGFloat(pixels) / box.width
    var place = CGAffineTransform(a: unit, b: 0, c: 0, d: -unit, tx: -box.minX * unit, ty: CGFloat(pixels) + box.minY * unit)
    guard let sun = sun.copy(using: &place), let wave = wave.copy(using: &place),
          let sunAndRidge = sunAndRidge.copy(using: &place) else { return nil }
    let all = CGRect(x: 0, y: 0, width: pixels, height: pixels)
    func fadeOut(_ context: CGContext, _ fade: (from: CGFloat, to: CGFloat)) -> CGImage? {
      keep(context, from: CGPoint(x: 0, y: CGFloat(pixels) - (fade.from - box.minY) * unit),
           to: CGPoint(x: 0, y: CGFloat(pixels) - (fade.to - box.minY) * unit))
      keep(context, from: CGPoint(x: sideFade * unit, y: 0), to: .zero)
      keep(context, from: CGPoint(x: CGFloat(pixels) - sideFade * unit, y: 0), to: CGPoint(x: pixels, y: 0))
      return context.makeImage()
    }
    lay(floor, in: wave, of: ground, pixels: pixels)
    carve(wave, in: under, dark: dark, scale: scale)
    guard let smooth = fadeOut(ground, floorFade), let shade = fadeOut(under, fade) else { return nil }
    lay(floor, in: sunAndRidge, of: whole, pixels: pixels)
    whole.draw(smooth, in: all)
    whole.draw(shade, in: all)
    carve(sun, in: whole, dark: dark, scale: scale)
    return whole.makeImage()
  }

  private static func context(_ pixels: Int) -> CGContext? {
    CGColorSpace(name: CGColorSpace.sRGB).flatMap {
      CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: $0,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
  }

  /// The picture's smooth tone in `shape`, in place of its dots.
  private static func lay(_ floor: CGImage?, in shape: CGPath, of context: CGContext, pixels: Int) {
    guard let floor else { return }
    let side = CGFloat(pixels), reach = Floor.reach
    context.saveGState()
    context.addPath(shape)
    context.clip()
    context.interpolationQuality = .high
    // Its reach is the same on every side, so it needs no turning over for y up.
    context.draw(floor, in: CGRect(x: reach.minX * side, y: reach.minY * side, width: reach.width * side, height: reach.height * side))
    context.restoreGState()
  }

  /// `shape` (pixels, y up) pressed in: its fill, the shadow inside its top and left, the light inside its bottom.
  private static func carve(_ shape: CGPath, in context: CGContext, dark: Bool, scale: CGFloat) {
    context.saveGState()
    defer { context.restoreGState() }
    context.addPath(shape)
    context.clip()
    // color: the carve's own fill (the design exception above)
    context.setFillColor(CGColor(gray: 0, alpha: dark ? 0.34 : 0.075))
    context.fill(shape.boundingBoxOfPath)
    // The shadow alone: its line is drawn a long way off and only its blurred copy falls in the shape.
    let away = shape.boundingBoxOfPath.width * 4
    var moved = CGAffineTransform(translationX: away, y: 0)
    context.saveGState()
    if let line = shape.copy(using: &moved) {
      // color: the concave recipe's inner shadow (recipe 4)
      let shade = CGColor(gray: 0, alpha: dark ? 0.55 : 0.13)
      // A Core Graphics blur is twice the deviation.
      context.setShadow(offset: CGSize(width: 0.6 * scale - away, height: -1.1 * scale), blur: 2 * 1.6 * scale, color: shade)
      context.setStrokeColor(NSColor.shadowBlack.cgColor)
      context.setLineWidth(3 * scale)
      context.addPath(line)
      context.strokePath()
    }
    context.restoreGState()
    // The light: a 0.75 pt line along the edges that face up from below, the shape less itself moved up.
    var raised = CGAffineTransform(translationX: 0, y: 0.75 * scale)
    if let above = shape.copy(using: &raised) {
      context.addPath(shape.subtracting(above))
      // color: the concave recipe's bottom light (recipe 4)
      context.setFillColor(CGColor(gray: 1, alpha: dark ? 0.09 : 0.6))
      context.fillPath()
    }
  }

  /// Keeps what's drawn at `from` and before it, fading to nothing at `to`.
  private static func keep(_ context: CGContext, from: CGPoint, to: CGPoint) {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let gradient = CGGradient(colorSpace: space, colorComponents: [0, 0, 0, 1, 0, 0, 0, 0], locations: [0, 1], count: 2) else { return }
    context.saveGState()
    context.setBlendMode(.destinationIn)
    context.drawLinearGradient(gradient, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.restoreGState()
  }
}
