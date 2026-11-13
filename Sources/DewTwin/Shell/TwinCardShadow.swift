import AppKit
import CoreImage
import DewCore
import QuartzCore

/// The page cards' levitation shadow (Surfaces.swift's `CardLevitationShadow`, on Core Animation): a soft lift below each
/// card and a faint contact edge all around it, black, stronger on a dark frame. The same design: the blurred shapes are
/// drawn once per radius, appearance and scale for a card just big enough for both corners (the slice), and each card's
/// layer stretches it between the corners (`contentsCenter`), so a card that resizes or slides is never blurred again.
/// One mask for all the window's cards cuts out every card, so a card's shadow never falls on its neighbour.
///
/// The numbers are today's (`lift`: 7 % light / 22 % dark, blur 6, 3 down; `contact`: 4 % / 14 %, blur 1.5, 0.5 down).
/// The blur is Core Image's Gaussian with SwiftUI's radius as its sigma; checked against today's pixels.
@MainActor
final class TwinCardShadow: NSView {
  struct Card: Equatable {
    var rect: CGRect
    var cornerRadius: CGFloat
    var coverRadius: CGFloat
  }

  struct Layer: Hashable {
    var lightOpacity: Double
    var darkOpacity: Double
    var blur: CGFloat
    var y: CGFloat
  }

  /// The shadow's layers: the cards' levitation, or a floating glass panel's (LiquidGlass.swift's `GlassPanelShadow`:
  /// 11 % light / 32 % dark, blur 16, 3 down; 7 % / 30 %, blur 1.5, 0.5 down; outside the panel only).
  struct Style: Hashable {
    var layers: [Layer]
    /// How far past a card its shadow reaches: an offset plus three blur radii.
    var reach: CGFloat { (layers.map { $0.y + 3 * $0.blur }.max() ?? 0).rounded(.up) }
    func cornerExtent(cornerRadius: CGFloat) -> CGFloat { cornerRadius + reach }

    static let levitation = Style(layers: [Layer(lightOpacity: 0.07, darkOpacity: 0.22, blur: 6, y: 3),
                                           Layer(lightOpacity: 0.04, darkOpacity: 0.14, blur: 1.5, y: 0.5)])
    /// The floating sidebar panel's (LiquidGlass.swift's `FloatingSidebarShadow`): 14 % light / 35 % dark, blur 18, 4
    /// down; 8 % / 30 %, blur 2, 1 down.
    static let floatingSidebar = Style(layers: [Layer(lightOpacity: 0.14, darkOpacity: 0.35, blur: 18, y: 4),
                                                Layer(lightOpacity: 0.08, darkOpacity: 0.3, blur: 2, y: 1)])
    static let glassPanel = Style(layers: [Layer(lightOpacity: 0.11, darkOpacity: 0.32, blur: 16, y: 3),
                                           Layer(lightOpacity: 0.07, darkOpacity: 0.3, blur: 1.5, y: 0.5)])
  }

  let style: Style
  private var reach: CGFloat { style.reach }

  private var sliceLayers: [CALayer] = []
  private let maskLayer = TwinStillShapeLayer()
  private var cards: [Card] = []

  init(style: Style = .levitation) {
    self.style = style
    super.init(frame: .zero)
    wantsLayer = true
    layer?.mask = maskLayer
    maskLayer.fillRule = .evenOdd
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  /// The cards casting the shadow, in this view's coordinates; `animation` moves them on the shell's curve.
  func show(_ newCards: [Card], animation: Animation?) {
    let cards = newCards.filter { $0.cornerRadius > 0 }
    self.cards = cards
    guard let layer else { return }
    let dark = ColorMath.isDark(effectiveAppearance)
    let scale = window?.backingScaleFactor ?? 2
    while sliceLayers.count < cards.count {
      let slice = TwinStillLayer()
      slice.actions = ["contents": NSNull()]
      layer.addSublayer(slice)
      sliceLayers.append(slice)
    }
    while sliceLayers.count > cards.count { sliceLayers.removeLast().removeFromSuperlayer() }
    let reach = self.reach
    for (slice, card) in zip(sliceLayers, cards) {
      let extent = style.cornerExtent(cornerRadius: card.cornerRadius)
      guard card.rect.width >= 2 * extent, card.rect.height >= 2 * extent,
            let image = Self.slice(style, cornerRadius: card.cornerRadius, dark: dark, scale: scale) else {
        slice.isHidden = true
        continue
      }
      slice.isHidden = false
      slice.contents = image
      slice.contentsScale = scale
      // The caps: everything but the middle point of the slice keeps its size.
      let side = CGFloat(image.width) / scale
      let cap = reach + extent
      slice.contentsCenter = CGRect(x: cap / side, y: cap / side, width: max(0, 1 - 2 * cap / side), height: max(0, 1 - 2 * cap / side))
      let frame = card.rect.insetBy(dx: -reach, dy: -reach)
      TwinLayerMotion.set(slice, frame: frame, animation: animation)
    }
    let path = CGMutablePath()
    path.addRect(bounds.insetBy(dx: -reach, dy: -reach))
    for card in cards {
      path.addPath(TwinShapes.roundedRect(card.rect, radius: card.coverRadius))
    }
    TwinLayerMotion.set(maskLayer, path: path, animation: animation)
  }

  /// Scales and fades the shadow with its card's own transition (SwiftUI's `.scale(…, anchor:)` and `.opacity` on a card
  /// whose shadow is its modifier: the shadow grows and shrinks with it). `point`: the scale's anchor in this view's
  /// (top-down) coordinates, the card's anchor point there. Inserting: from `scale` and clear to full size and opaque.
  func transition(scale: CGFloat, about point: CGPoint, inserting: Bool, animation: Animation, gated: Bool = true) {
    guard let layer else { return }
    let dx = point.x - layer.bounds.width * layer.anchorPoint.x
    let dy = point.y - layer.bounds.height * layer.anchorPoint.y
    var small = CATransform3DMakeTranslation(dx, dy, 0)
    small = CATransform3DScale(small, scale, scale, 1)
    small = CATransform3DTranslate(small, -dx, -dy, 0)
    if inserting {
      // A reused shadow may still be running its last card's leaving fade and shrink, and its presentation is that
      // card's last frame: both are stopped, and the new card's comes in from `scale` and clear explicitly (
      // it didn't scale in at all, or from the old anchor, part-visible).
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      TwinLayerMotion.stop(layer, "opacity")
      layer.removeAnimation(forKey: "twin.transform")
      layer.opacity = 0
      layer.transform = small
      CATransaction.commit()
      TwinLayerMotion.set(layer, "opacity", to: 1, animation: animation, gated: gated)
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      layer.transform = CATransform3DIdentity
      CATransaction.commit()
      if !gated || AnimationPolicy.app.enabled, let grow = animation.caAnimation(keyPath: "transform") as? CABasicAnimation {
        grow.fromValue = NSValue(caTransform3D: small)
        grow.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        layer.add(grow, forKey: "twin.transform")
      }
    } else {
      TwinLayerMotion.set(layer, "opacity", to: 0, animation: animation, gated: gated)
      TwinLayerMotion.replace(layer, "transform", to: NSValue(caTransform3D: small), animation: animation, gated: gated)
    }
  }

  /// Back to full size and opaque at once (before the shadow is shown for another card).
  func resetTransition() {
    guard let layer else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.removeAnimation(forKey: "twin.transform")
    TwinLayerMotion.stop(layer, "opacity")
    layer.opacity = 1
    layer.transform = CATransform3DIdentity
    CATransaction.commit()
  }

  // MARK: The slice

  private struct SliceKey: Hashable {
    var style: Style
    var cornerRadius: CGFloat
    var dark: Bool
    var scale: CGFloat
  }

  private static var slices: [SliceKey: CGImage] = [:]
  private static let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any])

  /// The blurred shapes of a card just big enough for both corners, with `reach` around it (today's `Cast`).
  static func slice(_ style: Style, cornerRadius: CGFloat, dark: Bool, scale: CGFloat) -> CGImage? {
    let key = SliceKey(style: style, cornerRadius: cornerRadius, dark: dark, scale: scale)
    if let image = slices[key] { return image }
    let reach = style.reach
    let inner = 2 * style.cornerExtent(cornerRadius: cornerRadius) + 2
    let side = inner + 2 * reach
    let pixels = Int((side * scale).rounded())
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let cg = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    var composite: CIImage?
    for layer in style.layers {
      // Each layer: the card's shape filled black at its opacity, blurred, moved down.
      guard let shapeContext = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
      shapeContext.scaleBy(x: scale, y: scale)
      shapeContext.setFillColor(CGColor(gray: 0, alpha: dark ? layer.darkOpacity : layer.lightOpacity))
      // Core Graphics' origin is at the bottom: "down" is −y.
      let rect = CGRect(x: reach, y: reach - layer.y, width: inner, height: inner)
      shapeContext.addPath(TwinShapes.roundedRect(rect, radius: cornerRadius))
      shapeContext.fillPath()
      guard let shape = shapeContext.makeImage() else { return nil }
      let blurred = CIImage(cgImage: shape).clampedToExtent()
        .applyingGaussianBlur(sigma: Double(layer.blur * scale))
        .cropped(to: CGRect(x: 0, y: 0, width: pixels, height: pixels))
      composite = composite.map { blurred.composited(over: $0) } ?? blurred
    }
    guard let composite, let blurredImage = context.createCGImage(composite, from: composite.extent) else { return nil }
    cg.draw(blurredImage, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
    let image = cg.makeImage()
    slices[key] = image
    return image
  }
}
