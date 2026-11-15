import AppKit
import Accelerate
import DewCore
import QuartzCore

/// The page cards' levitation shadow (Surfaces.swift's `CardLevitationShadow`, on Core Animation): a soft lift below each
/// card and a faint contact edge all around it, black, stronger on a dark frame. The same design: the blurred shapes are
/// drawn once per radius, appearance and scale for a card just big enough for both corners (the slice), and each card's
/// layer stretches it between the corners (eight pieces: four corners, four edges), so a card that resizes or slides is
/// never blurred again. Each card's cut-out is baked into its pieces; a mask cutting out every card is put on only while
/// one card's shadow can fall on its neighbour (split screen).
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

  /// Each card's eight pieces: its four corners at their own size, its four edges stretched along it, outside the card.
  private var pieceLayers: [[CALayer]] = []
  private let maskLayer = TwinStillShapeLayer()
  private var cards: [Card] = []

  init(style: Style = .levitation) {
    self.style = style
    super.init(frame: .zero)
    wantsLayer = true
    maskLayer.fillRule = .evenOdd
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  /// The cards casting the shadow, in this view's coordinates; `animation` moves them on the shell's curve.
  ///
  /// Each card's own cut-out (its cover shape) is baked into its pieces, and the pieces never cover the card past its
  /// corners: nothing is masked while one card shows, and the page's frames never reach a layer of this view. Only where
  /// a card's shadow can fall on another card (split screen: the gap is narrower than the shadow's reach) does one mask
  /// cut every card out, as it did for every window.
  ///
  /// `gated`: whether "Enable animations" off makes the move instant (`TwinLayerMotion`'s rule). A shadow following a raw
  /// `withAnimation` of today's (the command bar's Tab press) passes false, so it keeps moving with its card.
  func show(_ newCards: [Card], animation: Animation?, gated: Bool = true) {
    let cards = newCards.filter { $0.cornerRadius > 0 }
    self.cards = cards
    guard let layer else { return }
    let dark = ColorMath.isDark(effectiveAppearance)
    let scale = window?.backingScaleFactor ?? 2
    while pieceLayers.count < cards.count {
      let pieces = (0..<8).map { _ -> CALayer in
        let piece = TwinStillLayer()
        piece.actions = ["contents": NSNull()]
        layer.addSublayer(piece)
        return piece
      }
      pieceLayers.append(pieces)
    }
    while pieceLayers.count > cards.count { pieceLayers.removeLast().forEach { $0.removeFromSuperlayer() } }
    let reach = self.reach
    for (layers, card) in zip(pieceLayers, cards) {
      guard let slice = Self.slice(style, cornerRadius: card.cornerRadius, coverRadius: card.coverRadius, dark: dark, scale: scale),
            card.rect.width >= 2 * slice.extent, card.rect.height >= 2 * slice.extent else {
        layers.forEach { $0.isHidden = true }
        continue
      }
      let frames = Self.pieceFrames(card.rect, reach: slice.reach, cap: slice.reach + slice.extent)
      for (index, piece) in layers.enumerated() {
        piece.isHidden = false
        piece.contents = slice.pieces[index]
        piece.contentsScale = scale
        TwinLayerMotion.set(piece, frame: frames[index], animation: animation, gated: gated)
      }
    }
    // A card's shadow reaching another card: the one mask, cutting every card out.
    let overlaps = cards.indices.contains { i in
      cards.indices.contains { j in i != j && cards[i].rect.insetBy(dx: -reach, dy: -reach).intersects(cards[j].rect) }
    }
    guard overlaps else {
      if layer.mask != nil { layer.mask = nil }
      return
    }
    let path = CGMutablePath()
    path.addRect(bounds.insetBy(dx: -reach, dy: -reach))
    for card in cards {
      path.addPath(TwinShapes.roundedRect(card.rect, radius: card.coverRadius))
    }
    // Put on now: where the cards are going, at once (its last path is out of date).
    let attached = layer.mask === maskLayer
    if !attached { layer.mask = maskLayer }
    TwinLayerMotion.set(maskLayer, path: path, animation: attached ? animation : nil, gated: gated)
  }

  /// The eight pieces' frames around `rect`, in the order of `Slice.pieces`: corners top left, top right, bottom left,
  /// bottom right (each `cap` square, reaching `cap − reach` into the card), then the edges top, bottom, left, right
  /// (`reach` thick, outside the card, between the corners).
  private static func pieceFrames(_ rect: CGRect, reach: CGFloat, cap: CGFloat) -> [CGRect] {
    let outer = rect.insetBy(dx: -reach, dy: -reach)
    let between = CGSize(width: max(0, outer.width - 2 * cap), height: max(0, outer.height - 2 * cap))
    return [
      CGRect(x: outer.minX, y: outer.minY, width: cap, height: cap),
      CGRect(x: outer.maxX - cap, y: outer.minY, width: cap, height: cap),
      CGRect(x: outer.minX, y: outer.maxY - cap, width: cap, height: cap),
      CGRect(x: outer.maxX - cap, y: outer.maxY - cap, width: cap, height: cap),
      CGRect(x: outer.minX + cap, y: outer.minY, width: between.width, height: reach),
      CGRect(x: outer.minX + cap, y: outer.maxY - reach, width: between.width, height: reach),
      CGRect(x: outer.minX, y: outer.minY + cap, width: reach, height: between.height),
      CGRect(x: outer.maxX - reach, y: outer.minY + cap, width: reach, height: between.height),
    ]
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
    var coverRadius: CGFloat
    var dark: Bool
    var scale: CGFloat
  }

  /// A card's shadow, cut into its eight pieces (`pieceFrames`' order), and how far its corners reach into the card.
  struct Slice {
    var pieces: [CGImage]
    var extent: CGFloat
    /// The style's reach in whole pixels.
    var reach: CGFloat
  }

  private static var slices: [SliceKey: Slice] = [:]

  /// The blurred shapes of a card just big enough for both corners, with `reach` around it (today's `Cast`), with the
  /// card's cover shape cut out (what the mask did), cut into its corners and edges. Blurred on the CPU by Accelerate, a
  /// true Gaussian with SwiftUI's radius as its sigma and the edges extended (Core Image's `clampedToExtent`), in the
  /// slice's own sRGB values as Core Image's sRGB working space did. Core Image was the first thing in the launch to use
  /// it, so the window's first layout paid its setup: 73 to 81 ms (the launch lines' `twin.shell.cardShadow`); a
  /// 240-pixel slice takes Accelerate well under a millisecond.
  ///
  /// The corners reach the corner's extent into the card, and at least the cover's corner (a continuous corner runs
  /// 1.53 radii along each edge), in whole pixels so the pieces cut cleanly; the 2 pt between them is the stretched edge.
  static func slice(_ style: Style, cornerRadius: CGFloat, coverRadius: CGFloat, dark: Bool, scale: CGFloat) -> Slice? {
    let key = SliceKey(style: style, cornerRadius: cornerRadius, coverRadius: coverRadius, dark: dark, scale: scale)
    if let slice = slices[key] { return slice }
    guard scale > 0 else { return nil }
    let reach = (style.reach * scale).rounded(.up) / scale
    let extent = (max(style.cornerExtent(cornerRadius: cornerRadius), 1.52866483 * coverRadius) * scale).rounded(.up) / scale
    let inner = 2 * extent + 2
    let side = inner + 2 * reach
    let pixels = Int((side * scale).rounded())
    guard pixels > 0 else { return nil }
    let count = pixels * pixels
    // An alpha mask of `path`, at `alpha`.
    func coverage(_ path: CGPath, alpha: Double) -> [Float]? {
      var mask = [UInt8](repeating: 0, count: count)
      let drawn = mask.withUnsafeMutableBytes { bytes -> Bool in
        guard let context = CGContext(data: bytes.baseAddress, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: pixels,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
        context.scaleBy(x: scale, y: scale)
        context.setAlpha(alpha)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.addPath(path)
        context.fillPath()
        return true
      }
      return drawn ? mask.map { Float($0) / 255 } : nil
    }
    // The layers' coverage, composited: each over the ones before it (`a + below × (1 − a)`), all black.
    var total = [Float](repeating: 0, count: count)
    for layer in style.layers {
      // The card's shape at the layer's opacity, moved down (Core Graphics' origin is at the bottom: "down" is −y).
      let rect = CGRect(x: reach, y: reach - layer.y, width: inner, height: inner)
      guard var plane = coverage(TwinShapes.roundedRect(rect, radius: cornerRadius), alpha: dark ? layer.darkOpacity : layer.lightOpacity)
      else { return nil }
      gaussianBlur(&plane, side: pixels, sigma: Float(layer.blur * scale))
      for i in 0..<count { total[i] = plane[i] + total[i] * (1 - plane[i]) }
    }
    // The cut-out: nothing under the card's cover shape, its edge antialiased as the mask's was.
    guard let cover = coverage(TwinShapes.roundedRect(CGRect(x: reach, y: reach, width: inner, height: inner), radius: coverRadius), alpha: 1)
    else { return nil }
    for i in 0..<count { total[i] *= 1 - cover[i] }
    // Premultiplied black: only the alpha byte carries anything.
    var rgba = [UInt8](repeating: 0, count: count * 4)
    for i in 0..<count { rgba[i * 4 + 3] = UInt8(max(0, min(255, (total[i] * 255).rounded()))) }
    let image: CGImage? = rgba.withUnsafeMutableBytes { bytes in
      guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(data: bytes.baseAddress, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: pixels * 4,
                                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
      return context.makeImage()
    }
    guard let image else { return nil }
    // The pieces, in the image's pixels (top-down rows, as it shows).
    let r = Int((reach * scale).rounded())
    let c = Int(((reach + extent) * scale).rounded())
    let mid = pixels - 2 * c
    guard mid > 0 else { return nil }
    let rects = [
      CGRect(x: 0, y: 0, width: c, height: c),
      CGRect(x: pixels - c, y: 0, width: c, height: c),
      CGRect(x: 0, y: pixels - c, width: c, height: c),
      CGRect(x: pixels - c, y: pixels - c, width: c, height: c),
      CGRect(x: c, y: 0, width: mid, height: r),
      CGRect(x: c, y: pixels - r, width: mid, height: r),
      CGRect(x: 0, y: c, width: r, height: mid),
      CGRect(x: pixels - r, y: c, width: r, height: mid),
    ]
    let pieces = rects.compactMap { image.cropping(to: $0) }
    guard pieces.count == rects.count else { return nil }
    let slice = Slice(pieces: pieces, extent: extent, reach: reach)
    slices[key] = slice
    return slice
  }

  /// A separable Gaussian of `sigma` pixels over a square plane, 3 sigma each way, the edge pixels extended past the edges.
  private static func gaussianBlur(_ plane: inout [Float], side: Int, sigma: Float) {
    guard sigma > 0 else { return }
    let radius = Int((3 * sigma).rounded(.up))
    var kernel = (-radius...radius).map { x -> Float in exp(-Float(x * x) / (2 * sigma * sigma)) }
    let sum = kernel.reduce(0, +)
    kernel = kernel.map { $0 / sum }
    var scratch = [Float](repeating: 0, count: plane.count)
    let rowBytes = side * MemoryLayout<Float>.stride
    plane.withUnsafeMutableBytes { src in
      scratch.withUnsafeMutableBytes { dst in
        var a = vImage_Buffer(data: src.baseAddress, height: vImagePixelCount(side), width: vImagePixelCount(side), rowBytes: rowBytes)
        var b = vImage_Buffer(data: dst.baseAddress, height: vImagePixelCount(side), width: vImagePixelCount(side), rowBytes: rowBytes)
        let n = UInt32(kernel.count)
        // Across, into the scratch plane; then down, back into the plane.
        vImageConvolve_PlanarF(&a, &b, nil, 0, 0, kernel, 1, n, 0, vImage_Flags(kvImageEdgeExtend))
        vImageConvolve_PlanarF(&b, &a, nil, 0, 0, kernel, n, 1, 0, vImage_Flags(kvImageEdgeExtend))
      }
    }
  }
}
