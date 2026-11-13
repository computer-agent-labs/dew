import AppKit
import CoreImage
import DewCore
import QuartzCore

/// A tile pressed into the glass (Sidebar/Rows/Embossed.swift's `PressedInGlass` and `PressedInLight`, on Core Animation):
/// inside its rounded shape, a shadow along the edges that face up and left and a light along the ones that face down and
/// right, meeting on a line from the bottom-left corner's curve (63° round from the left side) to the middle of the right
/// side. The shadow is a 5 pt stroke, blurred 2 pt, 0.75 pt down, black at 14 % (50 % dark); the light a 4 pt stroke,
/// blurred 1.5 pt, 0.5 pt up, white at 90 % (16 % dark); each shaded by one linear gradient at right angles to the line,
/// fading out just where the other starts. Masked to the shape. Never takes the pointer.
///
/// A workspace open in another window shows this on its workspace row tile (the column's tile can take it too). A layer, so it sits between a
/// tile's chip and its icon; its host view needs `layerUsesCoreImageFilters` for the blurs.
final class TwinPressedInGlass: TwinStillLayer {
  private let shadowLayer = TwinStillLayer()
  private let shadowGradient = TwinStillGradientLayer()
  private let shadowStroke = TwinStillShapeLayer()
  private let lightLayer = TwinStillLayer()
  private let lightGradient = TwinStillGradientLayer()
  private let lightStroke = TwinStillShapeLayer()
  private let shapeMask = TwinStillShapeLayer()

  override init() {
    super.init()
    for l in [self, shadowLayer, shadowGradient, shadowStroke, lightLayer, lightGradient, lightStroke, shapeMask] as [CALayer] {
      l.actions = ["bounds": NSNull(), "position": NSNull(), "frame": NSNull(), "path": NSNull(), "colors": NSNull(), "locations": NSNull(),
                   "startPoint": NSNull(), "endPoint": NSNull(), "hidden": NSNull(), "sublayers": NSNull()]
    }
    for (container, gradient, stroke, width, blur) in [(shadowLayer, shadowGradient, shadowStroke, CGFloat(5), 2.0),
                                                       (lightLayer, lightGradient, lightStroke, CGFloat(4), 1.5)] {
      stroke.fillColor = nil
      stroke.strokeColor = NSColor.black.cgColor
      stroke.lineWidth = width
      gradient.mask = stroke
      container.addSublayer(gradient)
      container.filters = [CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: blur])].compactMap { $0 }
      addSublayer(container)
    }
    mask = shapeMask
  }

  override init(layer: Any) { super.init(layer: layer) }

  /// Room round the tile for the 5 pt stroke's outer half and its 2 pt blur.
  static let pad: CGFloat = 10

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// Lays it over `rect` (its superlayer's coordinates) with `cornerRadius`, dark or light. Add it to its superlayer first:
  /// whether that layer's y runs down on screen (`contentsAreFlipped`, a flipped view's) decides which way is up.
  func update(rect: CGRect, cornerRadius: CGFloat, dark: Bool) {
    let flipped = superlayer?.contentsAreFlipped() ?? true
    let axis = Axis(size: rect.size, cornerRadius: cornerRadius)
    func unit(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: flipped ? p.y : 1 - p.y) }
    let local = CGRect(origin: .zero, size: rect.size)
    let path = TwinShapes.continuous(local, radius: cornerRadius)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    frame = rect
    shapeMask.frame = local
    shapeMask.path = path
    for (container, gradient, stroke, dy, stops) in [
      (shadowLayer, shadowGradient, shadowStroke, CGFloat(0.75), axis.shadowStops(peak: dark ? 0.5 : 0.14)),
      (lightLayer, lightGradient, lightStroke, CGFloat(-0.5), axis.lightStops(peak: dark ? 0.16 : 0.9)),
    ] {
      // The shadow 0.75 pt down, the light 0.5 pt up. The whole stroke is drawn and blurred (half of it lies outside the
      // tile, and its blur bleeds back in), so the surface is the tile grown by `pad`; the gradient keeps the tile's own
      // unit points, and the shape mask cuts it back to the tile.
      container.frame = local.insetBy(dx: -Self.pad, dy: -Self.pad).offsetBy(dx: 0, dy: flipped ? dy : -dy)
      gradient.frame = container.bounds
      stroke.frame = gradient.bounds
      stroke.path = TwinShapes.continuous(local.offsetBy(dx: Self.pad, dy: Self.pad), radius: cornerRadius)
      let size = gradient.bounds.size
      func padded(_ u: CGPoint) -> CGPoint {
        CGPoint(x: (u.x * local.width + Self.pad) / max(1, size.width), y: (u.y * local.height + Self.pad) / max(1, size.height))
      }
      gradient.startPoint = unit(padded(axis.start))
      gradient.endPoint = unit(padded(axis.end))
      gradient.colors = stops.map(\.color)
      gradient.locations = stops.map { NSNumber(value: Double($0.location)) }
    }
    CATransaction.commit()
  }

  /// `PressedInLight`: where the shadow ends and the light starts, and the shading across the tile. One linear gradient at
  /// right angles to the line from the bottom-left corner's curve (63° round) to the middle of the right side, from the
  /// tile's farthest point on the shadow's side to its farthest on the light's.
  struct Axis {
    let start: CGPoint
    let end: CGPoint
    /// Where the line falls between `start` and `end`.
    let line: CGFloat

    init(size: CGSize, cornerRadius: CGFloat) {
      let w = max(size.width, 1), h = max(size.height, 1)
      let r = min(cornerRadius, w / 2, h / 2)
      let turn = 63 * Double.pi / 180
      let a = CGPoint(x: r - r * cos(turn), y: h - r + r * sin(turn))
      let b = CGPoint(x: w, y: h / 2)
      let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
      let length = max(hypot(b.x - a.x, b.y - a.y), 0.001)
      let n = CGVector(dx: (a.y - b.y) / length, dy: (b.x - a.x) / length)
      let reach = [CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0), CGPoint(x: 0, y: h), CGPoint(x: w, y: h)]
        .map { ($0.x - mid.x) * n.dx + ($0.y - mid.y) * n.dy }
      let near = reach.min() ?? -1, far = reach.max() ?? 1
      start = CGPoint(x: (mid.x + near * n.dx) / w, y: (mid.y + near * n.dy) / h)
      end = CGPoint(x: (mid.x + far * n.dx) / w, y: (mid.y + far * n.dy) / h)
      line = -near / max(far - near, 0.001)
    }

    /// Black: full over the top-left, still 80 % three quarters of the way to the line, none on it.
    func shadowStops(peak: Double) -> [(color: CGColor, location: CGFloat)] {
      [(NSColor.black.withAlphaComponent(peak).cgColor, 0), (NSColor.black.withAlphaComponent(peak * 0.8).cgColor, line * 0.75),
       (NSColor.black.withAlphaComponent(0).cgColor, line), (NSColor.black.withAlphaComponent(0).cgColor, 1)]
    }

    /// White: none on the line, three quarters of it a quarter of the way to the bottom-right corner, full there.
    func lightStops(peak: Double) -> [(color: CGColor, location: CGFloat)] {
      [(NSColor.white.withAlphaComponent(0).cgColor, 0), (NSColor.white.withAlphaComponent(0).cgColor, line),
       (NSColor.white.withAlphaComponent(peak * 0.75).cgColor, line + (1 - line) * 0.25), (NSColor.white.withAlphaComponent(peak).cgColor, 1)]
    }
  }
}
