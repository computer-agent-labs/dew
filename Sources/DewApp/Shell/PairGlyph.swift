import AppKit
import DewCore
import QuartzCore

/// The attach button's icon: a ring with a page in each half, the shape of the one row two attached pages share in the
/// sidebar. While they aren't attached its halves stand apart, one higher than the other.
///
/// Pointed at, it leans towards what a click does: the halves of an open ring come closer, a closed one opens a little.
/// With Reduce Motion a change crossfades instead (design rule M7); with "Allow Animations" off it's at once.
@MainActor
final class PairGlyph {
  /// The square it's drawn in, in points.
  static let side: CGFloat = 16
  private static let line: CGFloat = 1.25
  private static let lean = Animation.spring(response: 0.26, dampingFraction: 0.7)
  private static let click = Animation.spring(response: 0.32, dampingFraction: 0.72)

  let layer = StillLayer()
  /// The 16 pt drawing, scaled to the glyph's frame.
  private let drawing = StillLayer()
  /// The ring's left and right half, and the page in each.
  private let halves = [StillShapeLayer(), StillShapeLayer()]
  private let pages = [StillShapeLayer(), StillShapeLayer()]
  private var attached: Bool?
  private var closed: CGFloat?

  init() {
    drawing.anchorPoint = .zero
    drawing.bounds = CGRect(x: 0, y: 0, width: Self.side, height: Self.side)
    layer.addSublayer(drawing)
    for part in halves + pages {
      part.frame = drawing.bounds
      part.fillColor = nil
      part.lineWidth = Self.line
      part.lineCap = .round
      drawing.addSublayer(part)
    }
  }

  /// Its frame (in the layer it's in) and color.
  func place(_ frame: CGRect, color: NSColor, appearance: NSAppearance, scale: CGFloat) {
    layer.frame = frame
    // Its sublayers top-down, as the drawing is (as `ClutterBoxGlyph.place`).
    if !Shadow.runsDown(layer) { layer.isGeometryFlipped.toggle() }
    let k = frame.width / Self.side
    drawing.position = .zero
    drawing.transform = CATransform3DMakeScale(k, k, 1)
    let ink = color.cgColor(in: appearance)
    for half in halves { half.strokeColor = ink }
    for page in pages { page.fillColor = ink }
    for part in halves + pages { part.contentsScale = scale * k }
  }

  /// Shows whether the two are `attached`, `leaning` towards what a click does; `moving`: on its spring, else at once.
  func show(attached: Bool, leaning: Bool, moving: Bool) {
    let closed: CGFloat = attached ? (leaning ? 0.5 : 1) : (leaning ? 0.45 : 0)
    guard closed != self.closed else { return }
    var motion: Animation?
    if moving, self.closed != nil {
      if !Motion.reduceMotion {
        motion = AnimationPolicy.app(attached == self.attached ? Self.lean : Self.click)
      } else if AnimationPolicy.app.enabled {
        let fade = CATransition()
        fade.type = .fade
        fade.duration = Motion.duration(0.15)
        layer.add(fade, forKey: "dew.pairGlyph")
      }
    }
    (self.attached, self.closed) = (attached, closed)
    for (part, path) in zip(halves, Self.ring(closed)) { LayerMotion.set(part, path: path, animation: motion) }
    for (part, path) in zip(pages, Self.pages(closed)) { LayerMotion.set(part, path: path, animation: motion) }
  }

  /// It standing still, for a menu item.
  static func menuImage(attached: Bool) -> NSImage {
    let closed: CGFloat = attached ? 1 : 0
    // text-size: an NSMenu's item, at the menu's own size (macOS draws native menus; they never scale).
    let image = NSImage(size: CGSize(width: side, height: side), flipped: true) { _ in
      guard let context = NSGraphicsContext.current?.cgContext else { return false }
      context.setStrokeColor(.black)  // color: a template image's coverage
      context.setFillColor(.black)  // color: a template image's coverage
      context.setLineWidth(line)
      context.setLineCap(.round)
      for half in ring(closed) { context.addPath(half) }
      context.strokePath()
      for page in pages(closed) { context.addPath(page) }
      context.fillPath()
      return true
    }
    image.isTemplate = true
    return image
  }

  // MARK: The drawing, `closed` from 0 (apart) to 1 (one ring)

  nonisolated private static func mix(_ apart: CGFloat, _ one: CGFloat, _ closed: CGFloat) -> CGFloat { apart + (one - apart) * closed }

  nonisolated private static func ring(_ closed: CGFloat) -> [CGPath] {
    [half(1.125, to: mix(6.25, 8, closed), top: mix(2.625, 4.125, closed)),
     half(14.875, to: mix(9.75, 8, closed), top: mix(5.625, 4.125, closed))]
  }

  /// Half the ring along its line's middle: its closed side at `x`, its ends at `end`, open towards the other half. Always
  /// of the same pieces, so any two run into each other.
  nonisolated private static func half(_ x: CGFloat, to end: CGFloat, top: CGFloat) -> CGPath {
    let path = CGMutablePath(), bottom = top + 7.75, radius: CGFloat = 2.375
    path.move(to: CGPoint(x: end, y: top))
    path.addArc(tangent1End: CGPoint(x: x, y: top), tangent2End: CGPoint(x: x, y: bottom), radius: radius)
    path.addArc(tangent1End: CGPoint(x: x, y: bottom), tangent2End: CGPoint(x: end, y: bottom), radius: radius)
    path.addLine(to: CGPoint(x: end, y: bottom))
    return path
  }

  nonisolated private static func pages(_ closed: CGFloat) -> [CGPath] {
    let corners = [
      CGPoint(x: 2.75, y: mix(4.375, 5.875, closed)),
      CGPoint(x: 9, y: mix(7.375, 5.875, closed)),
    ]
    return corners.map { corner in
      CGPath(
        roundedRect: CGRect(origin: corner, size: CGSize(width: 4.25, height: 4.25)),
        cornerWidth: 1, cornerHeight: 1, transform: nil)
    }
  }
}
