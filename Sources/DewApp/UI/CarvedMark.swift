import AppKit
import DewCore

/// Dew's mark carved into the New Page, over its search: the app icon's sun and wave as one color pressed into the
/// paper. The wave fades out below, as the icon's glass does. Every app icon choice has this same shape, so the pick
/// doesn't change it.
///
/// The edges are the concave recipe's (`CardSlice`): a soft shadow just inside the top and left (a 3 pt line, blurred
/// 1.6, 0.6 right and 1.1 down) and a thin light inside the bottom. A still picture, drawn once per size, appearance and
/// scale.
// Design exception G5: the recipe fills a well with the frame's highlight, which vanishes on a near-white picture with
// no well round it; the mark takes a light black instead, so it reads as pressed in and stays quiet.
@MainActor
enum CarvedMark {
  private struct Key: Hashable {
    var side: CGFloat
    var dark: Bool
    var scale: CGFloat
  }

  private static var kept: [Key: CGImage] = [:]

  /// The mark `side` points across at `scale`, for a light or a dark picture.
  static func image(side: CGFloat, dark: Bool, scale: CGFloat) -> CGImage? {
    let key = Key(side: side, dark: dark, scale: scale)
    if let hit = kept[key] { return hit }
    guard let image = draw(side: side, dark: dark, scale: scale) else { return nil }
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
  /// How far in from each side the wave fades.
  private static let sideFade: CGFloat = 26

  /// The wave's top edge from the art's left to its right, moved down by `dy`.
  private static func addWave(to path: CGMutablePath, dy: CGFloat) {
    path.addLine(to: CGPoint(x: 262, y: 548 + dy))
    path.addCurve(to: CGPoint(x: 526, y: 565 + dy), control1: CGPoint(x: 345, y: 520 + dy), control2: CGPoint(x: 435, y: 531 + dy))
    path.addCurve(to: CGPoint(x: 762, y: 605 + dy), control1: CGPoint(x: 606, y: 595 + dy), control2: CGPoint(x: 680, y: 613 + dy))
  }

  /// The sun, above the ridge.
  private static var sun: CGPath {
    let disc = CGPath(ellipseIn: CGRect(x: sunCenter.x - sunRadius, y: sunCenter.y - sunRadius, width: 2 * sunRadius,
                                        height: 2 * sunRadius), transform: nil)
    let over = CGMutablePath()
    over.move(to: CGPoint(x: 262, y: 200))
    addWave(to: over, dy: -ridge * 0.7)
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

  private static func draw(side: CGFloat, dark: Bool, scale: CGFloat) -> CGImage? {
    let pixels = Int((side * scale).rounded())
    guard pixels > 0, let under = context(pixels), let whole = context(pixels) else { return nil }
    // The grid to pixels, top down.
    let unit = CGFloat(pixels) / box.width
    var place = CGAffineTransform(a: unit, b: 0, c: 0, d: -unit, tx: -box.minX * unit, ty: CGFloat(pixels) + box.minY * unit)
    guard let sun = sun.copy(using: &place), let wave = wave.copy(using: &place) else { return nil }
    carve(wave, in: under, dark: dark, scale: scale)
    keep(under, from: CGPoint(x: 0, y: CGFloat(pixels) - (fade.from - box.minY) * unit),
         to: CGPoint(x: 0, y: CGFloat(pixels) - (fade.to - box.minY) * unit))
    keep(under, from: CGPoint(x: sideFade * unit, y: 0), to: .zero)
    keep(under, from: CGPoint(x: CGFloat(pixels) - sideFade * unit, y: 0), to: CGPoint(x: pixels, y: 0))
    guard let faded = under.makeImage() else { return nil }
    whole.draw(faded, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
    carve(sun, in: whole, dark: dark, scale: scale)
    return whole.makeImage()
  }

  private static func context(_ pixels: Int) -> CGContext? {
    CGColorSpace(name: CGColorSpace.sRGB).flatMap {
      CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: $0,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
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
