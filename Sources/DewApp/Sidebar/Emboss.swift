import Accelerate
import AppKit
import DewCore
import QuartzCore

/// The emboss on favorite tiles and the selected pages' pills (Embossed.swift's `EmbossedEdges`, on Core Animation): a very
/// soft shadow outside the shape only (black 11.5 % light / 45 % dark, blur 1.5, 0.75 right and 1.25 down, cut out by
/// the shape), and the top light: liquid glass's, redrawn (`lightImage`): lit from straight above, a crisp band inside
/// the top edge with a soft glow under it, fading round the top corners, never along the sides or the bottom. Its color
/// and brightness are the theme's (`RimLight`, `ColorLevels.rim(on:)`): fixed in Light and Dark, the formula's in Magic
/// and Personal. Layers of their own, added under and over a pill.
///
/// Both are baked pictures (nothing costly at rest: no Core Image filter or mask). The shadow is blurred on the CPU
/// once per radius, appearance and scale into a slice just big enough for its corners and stretched between them
/// (`contentsCenter`, as `CardShadow` does), with the cut-out baked in; an axis too short for a slice gets the exact
/// size. The light follows the face's corners, so it's drawn per size (cached). `update` with what it showed last does
/// nothing, so a row laid out for its title alone sends no layer change.
@MainActor
final class Emboss {
  /// Glass at rest that rises when picked (a favorite, Ask Dew) is frosted: its light is spread along the top, not a
  /// glint, at this share of the raised light's, and there's none along the bottom.
  static let restingPeak = 0.3

  let shadow = StillLayer()
  let light = StillLayer()

  private struct Shown: Equatable {
    var rect: CGRect
    var cornerRadius: CGFloat
    var dark: Bool
    var isOn: Bool
    var scale: CGFloat
    var circle: Bool
    var circular: Bool
    var peak: Double?
    var rim: RimLight?
    var bottom: Double
    var withShadow: Bool
    var frosted: Bool
  }

  private var shown: Shown?

  init() {
    for layer in [shadow, light] {
      layer.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull(), "contentsCenter": NSNull(),
                       "contentsScale": NSNull(), "hidden": NSNull()]
    }
  }

  /// Lays it on `rect` (in the layers' superlayer coordinates, top-down), with `cornerRadius`, in `dark` or light.
  /// `scale`: the backing scale (nil: the scale of the view the layers are in). `circle`: the shadow of a circle (a
  /// square `rect`), as a continuous rounded rect at half its side is (the update card's restart button); the
  /// continuous path here caps the corners at a third of the side instead. `circular`: the shadow's shape with circular
  /// corners, for a round shape (the workspace title's bubble: `.embossed(cornerRadius: 15)` on a 30 pt circle; a pixel
  /// sweep, 20 Nov 2026). Both off by default. `peak`: the light's brightest white instead of the page rows'
  /// (`EmbossedEdges.peak`: Lazy Search's highlighted row takes full white in light). `rim`: the theme's light for this
  /// face (`ThemeLevels.rim(dark:on:)`), with no default: every call names it, or a white line shows on Magic and
  /// Personal (design rule G2); nil, given on purpose, the fixed themes' on Background 2. `withShadow` false: the light alone
  /// (Ask Dew's key, design rule X13). `bottom`: a light along the bottom too, this share of the top's (`lightImage`).
  func update(rect: CGRect, cornerRadius: CGFloat, dark: Bool, isOn: Bool, scale: CGFloat? = nil, circle: Bool = false,
              circular: Bool = false, peak: Double? = nil, rim: RimLight?, bottom: Double = 0, withShadow: Bool = true, frosted: Bool = false) {
    let on = isOn && rect.width > 0 && rect.height > 0
    let now = Shown(rect: rect, cornerRadius: cornerRadius, dark: dark, isOn: on, scale: scale ?? hostScale, circle: circle,
                    circular: circular, peak: peak, rim: rim, bottom: bottom, withShadow: withShadow, frosted: frosted)
    guard now != shown else { return }
    shown = now
    let shadowOn = on && withShadow
    if shadow.isHidden == shadowOn { shadow.isHidden = !shadowOn }
    if light.isHidden == on { light.isHidden = !on }
    guard on else { return }
    let scale = now.scale
    // The shadow.
    let reach = Self.reach
    if !shadowOn {
      // Left as it was, hidden.
    } else if let slice = Self.shadowSlice(for: rect.size, cornerRadius: cornerRadius, dark: dark, scale: scale, circle: circle,
                                           circular: circular) {
      if shadow.contents as AnyObject? !== slice.image { shadow.contents = slice.image }
      if shadow.contentsScale != scale { shadow.contentsScale = scale }
      if shadow.contentsCenter != slice.center { shadow.contentsCenter = slice.center }
      let width = slice.stretchesAcross ? rect.width + 2 * reach : CGFloat(slice.image.width) / scale
      let height = slice.stretchesDown ? rect.height + 2 * reach : CGFloat(slice.image.height) / scale
      shadow.frame = CGRect(x: rect.minX - reach, y: rect.minY - reach, width: width, height: height)
    } else {
      shadow.contents = nil
    }
    // The light.
    if let slice = Self.lightSlice(for: rect.size, cornerRadius: cornerRadius, dark: dark, scale: scale, peak: peak, rim: rim,
                                   bottom: bottom, frosted: frosted, circle: circle, circular: circular) {
      if light.contents as AnyObject? !== slice.image { light.contents = slice.image }
      if light.contentsScale != scale { light.contentsScale = scale }
      if light.contentsCenter != slice.center { light.contentsCenter = slice.center }
      // Whole pixels, as the picture drawn whole was: a fractional width isn't stretched by part of a pixel.
      let width = slice.stretchesAcross ? (rect.width * scale).rounded(.up) / scale : CGFloat(slice.image.width) / scale
      let height = slice.stretchesDown ? (rect.height * scale).rounded(.up) / scale : CGFloat(slice.image.height) / scale
      light.frame = CGRect(x: rect.minX, y: rect.minY, width: width, height: height)
    } else {
      light.contents = nil
    }
  }

  /// The scale of the first view-backed layer above the emboss (AppKit keeps a view's layer at its window's scale).
  private var hostScale: CGFloat {
    var layer = shadow.superlayer ?? light.superlayer
    while let current = layer {
      if let view = current.delegate as? NSView { return view.window?.backingScaleFactor ?? current.contentsScale }
      layer = current.superlayer
    }
    return NSScreen.main?.backingScaleFactor ?? 2
  }

  // MARK: The baked pictures

  /// How far past the shape the shadow's picture reaches (its offset plus three blurs fit well inside).
  static let reach: CGFloat = 8
  private static let shadowBlur: CGFloat = 1.5
  private static let shadowOffset = CGSize(width: 0.75, height: 1.25)

  private struct ShadowKey: Hashable {
    var width: CGFloat
    var height: CGFloat
    var cornerRadius: CGFloat
    var dark: Bool
    var scale: CGFloat
    var circle = false
    var circular = false
  }

  struct ShadowSlice {
    var image: CGImage
    var center: CGRect
    var stretchesAcross: Bool
    var stretchesDown: Bool
  }

  private static var shadowImages: [ShadowKey: CGImage] = [:]

  /// From each edge of the shape, how far its corners change the shadow: the continuous corner (1.52866 × radius), the
  /// offset and three blurs. Past that, along the edge, every line of the shadow is the same.
  private static func cornerZone(_ cornerRadius: CGFloat) -> CGFloat {
    (1.52866483 * max(0, cornerRadius) + max(shadowOffset.width, shadowOffset.height) + 3 * shadowBlur).rounded(.up)
  }

  /// The shadow for a shape of `size`: a slice whose middle stretches along each axis long enough to have one.
  static func shadowSlice(for size: CGSize, cornerRadius: CGFloat, dark: Bool, scale: CGFloat, circle: Bool = false,
                          circular: Bool = false) -> ShadowSlice? {
    guard size.width > 0, size.height > 0, scale > 0 else { return nil }
    let zone = cornerZone(cornerRadius)
    let sliceSide = 2 * zone + 2
    // A circle is drawn whole (no straight edge to stretch).
    let across = !circle && size.width > sliceSide, down = !circle && size.height > sliceSide
    let key = ShadowKey(width: across ? sliceSide : size.width, height: down ? sliceSide : size.height,
                        cornerRadius: cornerRadius, dark: dark, scale: scale, circle: circle, circular: circular)
    let image: CGImage
    if let cached = shadowImages[key] {
      image = cached
    } else {
      guard let drawn = drawShadow(key) else { return nil }
      if shadowImages.count >= 64 { shadowImages.removeAll() }
      shadowImages[key] = drawn
      image = drawn
    }
    let w = CGFloat(image.width) / scale, h = CGFloat(image.height) / scale
    let cap = reach + zone
    let center = CGRect(x: across ? cap / w : 0, y: down ? cap / h : 0,
                        width: across ? max(0, 1 - 2 * cap / w) : 1, height: down ? max(0, 1 - 2 * cap / h) : 1)
    return ShadowSlice(image: image, center: center, stretchesAcross: across, stretchesDown: down)
  }

  /// The whole shadow for a shape of `size`, unsliced: `reach` past each edge, its top left `reach` up and left of the
  /// shape's. For a picture drawn off screen too (`render(in:)`, the theme cards' stills), where a stretched slice
  /// (`contentsCenter`) isn't sure to draw as on screen.
  static func shadowImage(size: CGSize, cornerRadius: CGFloat, dark: Bool, scale: CGFloat) -> CGImage? {
    guard size.width > 0, size.height > 0, scale > 0 else { return nil }
    let key = ShadowKey(width: size.width, height: size.height, cornerRadius: cornerRadius, dark: dark, scale: scale)
    if let cached = shadowImages[key] { return cached }
    guard let drawn = drawShadow(key) else { return nil }
    if shadowImages.count >= 64 { shadowImages.removeAll() }
    shadowImages[key] = drawn
    return drawn
  }

  /// The shape at the shadow's opacity, moved by its offset, blurred (a Gaussian with the blur as its sigma, Core Image's
  /// `CIGaussianBlur` on the shape layer before), times what's outside the shape (the even-odd mask before).
  private static func drawShadow(_ key: ShadowKey) -> CGImage? {
    let reach = Self.reach, scale = key.scale
    let pixelsW = Int(((key.width + 2 * reach) * scale).rounded(.up))
    let pixelsH = Int(((key.height + 2 * reach) * scale).rounded(.up))
    guard pixelsW > 0, pixelsH > 0 else { return nil }
    let count = pixelsW * pixelsH
    let shape = CGRect(x: reach, y: reach, width: key.width, height: key.height)
    /// The coverage of `path` (top-down points) as 0…1 per pixel, row 0 at the top.
    func coverage(_ path: CGPath, alpha: CGFloat) -> [Float]? {
      var mask = [UInt8](repeating: 0, count: count)
      let drawn = mask.withUnsafeMutableBytes { bytes -> Bool in
        guard let context = CGContext(data: bytes.baseAddress, width: pixelsW, height: pixelsH, bitsPerComponent: 8, bytesPerRow: pixelsW,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
        context.translateBy(x: 0, y: CGFloat(pixelsH))
        context.scaleBy(x: scale, y: -scale)
        context.setAlpha(alpha)
        context.setFillColor(CGColor(gray: 0, alpha: 1))   // color: a mask's coverage
        context.addPath(path)
        context.fillPath()
        return true
      }
      return drawn ? mask.map { Float($0) / 255 } : nil
    }
    // The offset (0.75, 1.25) on the blurred shape goes to whole device pixels: at 1x the shadow lies 1 pixel right and
    // 1 down (the reference capture's edges read 18/11/4/1 levels below the shape and right of it, a 1.5 sigma Gaussian
    // 1 pixel out; the exact 1.25 read 20/13/6/2). So the offset goes to the nearest pixel.
    let offset = shape.offsetBy(dx: (shadowOffset.width * scale).rounded() / scale, dy: (shadowOffset.height * scale).rounded() / scale)
    func outline(_ rect: CGRect) -> CGPath {
      key.circle ? CGPath(ellipseIn: rect, transform: nil)
        : key.circular ? Shapes.circular(rect, radius: key.cornerRadius) : Shapes.continuous(rect, radius: key.cornerRadius)
    }
    guard var plane = coverage(outline(offset), alpha: key.dark ? 0.45 : 0.115),
          let inside = coverage(outline(shape), alpha: 1) else { return nil }
    gaussianBlur(&plane, width: pixelsW, height: pixelsH, sigma: Float(shadowBlur * scale))
    // Premultiplied black: only the alpha byte carries anything.
    var rgba = [UInt8](repeating: 0, count: count * 4)
    for i in 0..<count { rgba[i * 4 + 3] = UInt8(max(0, min(255, (plane[i] * (1 - inside[i]) * 255).rounded()))) }
    return rgba.withUnsafeMutableBytes { bytes in
      guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(data: bytes.baseAddress, width: pixelsW, height: pixelsH, bitsPerComponent: 8, bytesPerRow: pixelsW * 4,
                                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
      return context.makeImage()
    }
  }

  /// A separable Gaussian of `sigma` pixels, 3 sigma each way; the plane's edges are clear, so extending them adds nothing.
  nonisolated static func gaussianBlur(_ plane: inout [Float], width: Int, height: Int, sigma: Float) {
    guard sigma > 0 else { return }
    let radius = Int((3 * sigma).rounded(.up))
    var kernel = (-radius...radius).map { x -> Float in exp(-Float(x * x) / (2 * sigma * sigma)) }
    let sum = kernel.reduce(0, +)
    kernel = kernel.map { $0 / sum }
    var scratch = [Float](repeating: 0, count: plane.count)
    let rowBytes = width * MemoryLayout<Float>.stride
    plane.withUnsafeMutableBytes { src in
      scratch.withUnsafeMutableBytes { dst in
        var a = vImage_Buffer(data: src.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: rowBytes)
        var b = vImage_Buffer(data: dst.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: rowBytes)
        let n = UInt32(kernel.count)
        // Across, into the scratch plane; then down, back into the plane.
        vImageConvolve_PlanarF(&a, &b, nil, 0, 0, kernel, 1, n, 0, vImage_Flags(kvImageEdgeExtend))
        vImageConvolve_PlanarF(&b, &a, nil, 0, 0, kernel, n, 1, 0, vImage_Flags(kvImageEdgeExtend))
      }
    }
  }

  struct LightSlice {
    var image: CGImage
    var center: CGRect
    var stretchesAcross: Bool
    var stretchesDown: Bool
  }

  private struct LightKey: Hashable {
    var width: CGFloat
    var height: CGFloat
    var cornerRadius: CGFloat
    var dark: Bool
    var scale: CGFloat
    var peak: Double
    var color: RGBA
    var bottom: Double
    var frosted = false
    var circle = false
    var circular = false
    var trimmed = false
  }

  private struct LightMaskKey: Hashable {
    var width: CGFloat
    var height: CGFloat
    var cornerRadius: CGFloat
    var scale: CGFloat
    var bottom: Double
    var frosted: Bool
    var circle: Bool
    var circular: Bool
    var trimmed: Bool
  }

  private struct LightMask {
    var pixelsW: Int
    var pixelsH: Int
    /// Per-pixel weight (`depth * turn`, or `max(top, bottom * band)` when `bottom > 0`), independent of color/peak.
    var weights: [Float]
  }

  private static var lightImages: [LightKey: CGImage] = [:]
  private static var lightImageOrder: [LightKey] = []
  /// `lightImage`'s pictures, drawn whole: their own, smaller store, as a popover body's is far larger than a slice.
  private static var wholeLightImages: [LightKey: CGImage] = [:]
  private static var lightMasks: [LightMaskKey: LightMask] = [:]
  private static var lightMaskOrder: [LightMaskKey] = []

  /// From each side edge of the shape, how far the top corners change the light: the corner curve (1.52866 × radius
  /// continuous, 1 × circular) or the light's reach, plus 1 pt margin. Past this, every column along the top is identical.
  private static func lightCornerZone(cornerRadius: CGFloat, circular: Bool) -> CGFloat {
    max((circular ? 1.0 : 1.52866483) * max(0, cornerRadius), lightReach).rounded(.up) + 1
  }

  /// The shape the light's picture is drawn for (`lightSlice`, `lightImage`): past the corners every column along the top
  /// is the same, and past the light's depth every row, so a sample of the corners and a column or row between them is
  /// stretched to the shape. It's as tall as the corners reach at least (`zone`): a shorter one caps their radius
  /// (`Shapes.continuous`, a third of its height), and the light would follow a tighter corner than the face's. A sample
  /// stretched keeps the shape's part of a pixel (its width less whole pixels), so its far corner falls on the pixels the
  /// whole shape's does, and the layer on whole pixels (`update`).
  private static func lightSample(for size: CGSize, cornerRadius: CGFloat, scale: CGFloat, bottom: Double, circle: Bool,
                                  circular: Bool)
    -> (zone: CGFloat, vZone: CGFloat, across: Bool, down: Bool, trimmed: Bool, width: CGFloat, height: CGFloat) {
    let zone = lightCornerZone(cornerRadius: cornerRadius, circular: circular)
    let sliceW = 2 * zone + 2
    let across = !circle && size.width > sliceW
    let topDepth = lightDepth(cornerRadius: cornerRadius, height: size.height)
    let vZone = topDepth.rounded(.up) + 1
    let reach = max(vZone, zone)
    let sliceH = 2 * reach + 2
    let down = bottom > 0 && !circle && size.height > sliceH
    let trimmed = bottom == 0
    func sample(_ length: CGFloat, _ slice: CGFloat) -> CGFloat { length - ((length - slice) * scale).rounded(.down) / scale }
    let width = across ? sample(size.width, sliceW) : size.width
    // A trimmed top-only light has the same top rows for any height past `2 * reach`: one slice for them all.
    let height = down ? sample(size.height, sliceH) : (trimmed && !circle && size.height > 2 * reach ? 2 * reach : size.height)
    return (zone, vZone, across, down, trimmed, width, height)
  }

  /// The top light as a stretchable slice (`contentsCenter`, like `shadowSlice`): sliced horizontally past the corners
  /// and trimmed to `lightDepth` vertically when `bottom == 0` (or sliced vertically when `bottom > 0`).
  static func lightSlice(for size: CGSize, cornerRadius: CGFloat, dark: Bool, scale: CGFloat, peak: Double? = nil,
                         rim: RimLight?, bottom: Double = 0, frosted: Bool = false, circle: Bool = false,
                         circular: Bool = false) -> LightSlice? {
    guard size.width > 0, size.height > 0, scale > 0 else { return nil }
    let rim = rim ?? ThemeLevels.fixed.rim(dark: dark)
    let (zone, vZone, across, down, trimmed, sampleW, sampleH) = lightSample(for: size, cornerRadius: cornerRadius,
                                                                            scale: scale, bottom: bottom, circle: circle,
                                                                            circular: circular)

    let key = LightKey(width: sampleW, height: sampleH, cornerRadius: cornerRadius, dark: dark, scale: scale,
                       peak: peak ?? rim.peak, color: rim.color, bottom: bottom, frosted: frosted, circle: circle, circular: circular,
                       trimmed: trimmed)
    let image: CGImage
    if let kept = lightImages[key] {
      image = kept
    } else {
      let maskKey = LightMaskKey(width: sampleW, height: sampleH, cornerRadius: cornerRadius, scale: scale,
                                 bottom: bottom, frosted: frosted, circle: circle, circular: circular, trimmed: trimmed)
      guard let mask = lightMask(for: maskKey),
            let drawn = tintLightMask(mask, color: key.color, peak: key.peak) else { return nil }
      storeLightImage(drawn, for: key)
      image = drawn
    }
    let w = CGFloat(image.width) / scale, h = CGFloat(image.height) / scale
    let center = CGRect(x: across ? zone / w : 0, y: down ? vZone / h : 0,
                        width: across ? max(0, 1 - 2 * zone / w) : 1, height: down ? max(0, 1 - 2 * vZone / h) : 1)
    return LightSlice(image: image, center: center, stretchesAcross: across, stretchesDown: down)
  }

  /// The top light for a shape of `size`: liquid glass's light, redrawn (the top of Apple's own glass buttons on the
  /// iPhone). Lit from straight above: a crisp band just inside the top edge, brightest at the edge, with a soft glow under
  /// it (`lightProfile`), fading round each top corner as the edge turns from the top (the square of its cosine) and gone
  /// where the corner meets the side: never along the sides or the bottom. Each pixel's depth is measured from the
  /// face's own continuous edge (`lightDepths`), so the band follows its corners exactly.
  /// `peak`: another opacity at the edge than the rim's (`EmbossedEdges.peak`). `rim`: the theme's light for the face, with
  /// no default (design rule G2: every call names it; nil, given on purpose, the fixed themes' on Background 2,
  /// `ThemeLevels.fixed`). `bottom`: a field's light along its bottom as well, this share of the
  /// top's, its band alone (no glow), as Apple's glass draws a field's (the sidebar's address); 0, none, as on every
  /// raised part.
  /// `cached`: kept for the next ask of the same size (the page rows', the same few sizes again and again); off for a
  /// one-off size (a popover's body), which would only fill the cache.
  /// `circle`, `circular`: the light follows a round face's own edge (`update`'s), never the continuous corner, which
  /// caps a circle's corners at a third of its side and drew a rounded square's flat top band over the workspace title's
  /// round bubble.
  static func lightImage(size: CGSize, cornerRadius: CGFloat, dark: Bool, scale: CGFloat, peak: Double? = nil,
                         rim: RimLight?, bottom: Double = 0, frosted: Bool = false, cached: Bool = true, circle: Bool = false,
                         circular: Bool = false) -> CGImage? {
    guard size.width > 0, size.height > 0, scale > 0 else { return nil }
    let rim = rim ?? ThemeLevels.fixed.rim(dark: dark)
    let key = LightKey(width: size.width, height: size.height, cornerRadius: cornerRadius, dark: dark, scale: scale,
                       peak: peak ?? rim.peak, color: rim.color, bottom: bottom, frosted: frosted, circle: circle, circular: circular,
                       trimmed: false)
    if cached, let kept = wholeLightImages[key] { return kept }
    // Drawn whole, for the shape's own size: its callers (hint cards, popovers, onboarding) draw a few sizes, off a
    // swipe's path. The layers take the sampled slice (`lightSlice`). The picture is kept, never its mask (a float a
    // pixel, four times the picture).
    let maskKey = LightMaskKey(width: size.width, height: size.height, cornerRadius: cornerRadius, scale: scale,
                               bottom: bottom, frosted: frosted, circle: circle, circular: circular, trimmed: false)
    guard let mask = lightMask(for: maskKey, keep: false),
          let image = tintLightMask(mask, color: key.color, peak: key.peak) else { return nil }
    guard cached else { return image }
    if wholeLightImages.count >= 64 { wholeLightImages.removeAll() }
    wholeLightImages[key] = image
    return image
  }

  private static func storeLightImage(_ image: CGImage, for key: LightKey) {
    if lightImageOrder.count >= 256 {
      let drop = lightImageOrder.prefix(64)
      for old in drop { lightImages.removeValue(forKey: old) }
      lightImageOrder.removeFirst(drop.count)
    }
    lightImages[key] = image
    lightImageOrder.append(key)
  }

  /// Drops the light masks and the tinted light images, sliced and whole (under macOS memory pressure): the next ask
  /// draws them again.
  static func clearCaches() {
    lightImages.removeAll()
    lightImageOrder.removeAll()
    wholeLightImages.removeAll()
    lightMasks.removeAll()
    lightMaskOrder.removeAll()
  }
  /// Test only: cached light-mask entry count.
  static var lightMasksCountForTesting: Int { lightMasks.count }
  /// Test only: cached light-image entry count (slices).
  static var lightImagesCountForTesting: Int { lightImages.count }
  /// Test only: cached whole light-picture entry count (`lightImage`).
  static var wholeLightImagesCountForTesting: Int { wholeLightImages.count }

  /// `keep` false: not kept (`lightImage`'s whole masks: it keeps only the picture).
  private static func lightMask(for key: LightMaskKey, keep: Bool = true) -> LightMask? {
    if let hit = lightMasks[key] { return hit }
    let size = CGSize(width: key.width, height: key.height)
    let pixelsW = Int((size.width * key.scale).rounded(.up))
    let fullH = Int((size.height * key.scale).rounded(.up))
    let shape = LightShape(circle: key.circle, circular: key.circular)
    guard pixelsW > 0, fullH > 0,
          let depths = lightDepths(size: size, cornerRadius: key.cornerRadius, scale: key.scale, shape: shape,
                                    frosted: key.frosted) else { return nil }
    let topRows = depths.count / pixelsW
    let pixelsH = key.trimmed ? topRows : fullH
    guard pixelsH > 0 else { return nil }
    // A circle's corner is its whole half (the turn from the top runs across it).
    let corner = max(0.5, key.circle ? min(size.width, size.height) / 2 : min(key.cornerRadius, size.width / 2, size.height / 2))
    var weights = [Float](repeating: 0, count: pixelsW * pixelsH)
    var passes: [(depths: [Float], share: Float, flipped: Bool)] = [(depths, 1, false)]
    if key.bottom > 0, let band = lightDepths(size: size, cornerRadius: key.cornerRadius, scale: key.scale, shape: shape, glow: false) {
      passes.append((band, Float(key.bottom), true))
    }
    for pass in passes {
      let rows = pass.depths.count / pixelsW
      for row in 0..<rows {
        let y = (CGFloat(row) + 0.5) / key.scale
        let target = pass.flipped ? pixelsH - 1 - row : row
        guard target >= 0, target < pixelsH else { continue }
        let srcRow = row * pixelsW
        let dstRow = target * pixelsW
        for column in 0..<pixelsW {
          let depth = pass.depths[srcRow + column]
          guard depth > 0 else { continue }
          let x = (CGFloat(column) + 0.5) / key.scale
          let dx = x < corner ? x - corner : x > size.width - corner ? x - (size.width - corner) : 0
          var turn: Float = 1
          if dx != 0 {
            let up = corner - y
            guard up > 0 else { continue }
            let cosine = Float(up / (dx * dx + up * up).squareRoot())
            turn = cosine * cosine
          }
          let w = pass.share * depth * turn
          if w > weights[dstRow + column] { weights[dstRow + column] = w }
        }
      }
    }
    let mask = LightMask(pixelsW: pixelsW, pixelsH: pixelsH, weights: weights)
    guard keep else { return mask }
    if lightMaskOrder.count >= 128 {
      let drop = lightMaskOrder.prefix(32)
      for old in drop { lightMasks.removeValue(forKey: old) }
      lightMaskOrder.removeFirst(drop.count)
    }
    lightMasks[key] = mask
    lightMaskOrder.append(key)
    return mask
  }

  private static func tintLightMask(_ mask: LightMask, color: RGBA, peak: Double) -> CGImage? {
    let count = mask.pixelsW * mask.pixelsH
    var rgba = [UInt8](repeating: 0, count: count * 4)
    let cr = color.r * 255, cg = color.g * 255, cb = color.b * 255
    mask.weights.withUnsafeBufferPointer { weights in
      rgba.withUnsafeMutableBufferPointer { dst in
        for i in 0..<count {
          let w = weights[i]
          guard w > 0 else { continue }
          let alpha = min(1.0, peak * Double(w))
          guard alpha > 0 else { continue }
          let base = i * 4
          dst[base] = UInt8((cr * alpha).rounded())
          dst[base + 1] = UInt8((cg * alpha).rounded())
          dst[base + 2] = UInt8((cb * alpha).rounded())
          dst[base + 3] = UInt8((alpha * 255).rounded())
        }
      }
    }
    return makeRGBAImage(&rgba, width: mask.pixelsW, height: mask.pixelsH)
  }

  private static func makeRGBAImage(_ rgba: inout [UInt8], width: Int, height: Int) -> CGImage? {
    rgba.withUnsafeMutableBytes { bytes -> CGImage? in
      guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
      return context.makeImage()
    }
  }

  /// How deep the light reaches in from the top edge: its band and the glow under it (`lightAt`).
  static let lightReach: CGFloat = 7.5

  /// How far down the light's picture has anything in it: the light's reach, or the corners' (the light fades to nothing
  /// where a corner meets its side), never past the middle (the bottom edge's depth would take over).
  static func lightDepth(cornerRadius: CGFloat, height: CGFloat) -> CGFloat {
    min(height / 2, max(lightReach, cornerRadius) + 1)
  }

  /// Each pixel's light across the edge (`lightProfile` at its depth in from the face's continuous edge), 0 to 1, for the
  /// top rows down to `lightDepth`: the face, then the face a pixel in, and so on, each ring between two at its own
  /// row's value, its edges smoothed by their antialiasing. Rows top-down, `pixelsW` wide.
  /// The face's outline the light follows: a circle (`circle`: an ellipse in its square), circular corners
  /// (`circular`), or by default the continuous corner.
  private struct LightShape {
    var circle = false
    var circular = false

    func path(_ rect: CGRect, radius: CGFloat) -> CGPath {
      circle ? CGPath(ellipseIn: rect, transform: nil)
        : circular ? Shapes.circular(rect, radius: radius) : Shapes.continuous(rect, radius: radius)
    }
  }

  private static func lightDepths(size: CGSize, cornerRadius: CGFloat, scale: CGFloat, shape: LightShape = LightShape(),
                                  glow: Bool = true, frosted: Bool = false) -> [Float]? {
    let pixelsW = Int((size.width * scale).rounded(.up))
    let rows = min(Int((size.height * scale).rounded(.up)), Int((lightDepth(cornerRadius: cornerRadius, height: size.height) * scale).rounded(.up)))
    guard pixelsW > 0, rows > 0 else { return nil }
    let count = pixelsW * rows
    let graySpace = CGColorSpaceCreateDeviceGray()
    let fillColor = CGColor(gray: 0, alpha: 1)   // color: a mask's coverage

    /// Rasterizes the face `inset` points in into `mask` (0…255 coverage per pixel, top `rows` rows).
    func rasterize(inset: CGFloat, into mask: inout [UInt8]) -> Bool {
      mask.withUnsafeMutableBytes { bytes in
        memset(bytes.baseAddress, 0, count)
        let rect = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
        guard rect.width > 0, rect.height > 0 else { return }
        guard let context = CGContext(data: bytes.baseAddress, width: pixelsW, height: rows, bitsPerComponent: 8, bytesPerRow: pixelsW,
                                      space: graySpace, bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return }
        // Top-down points from the face's top: what's below the rows falls outside.
        context.translateBy(x: 0, y: CGFloat(rows))
        context.scaleBy(x: scale, y: -scale)
        context.setFillColor(fillColor)
        context.addPath(shape.path(rect, radius: max(0, cornerRadius - inset)))
        context.fillPath()
      }
      return true
    }

    let rings = Int((lightReach * scale).rounded(.up))
    var outer = [UInt8](repeating: 0, count: count)
    var inner = [UInt8](repeating: 0, count: count)
    guard rasterize(inset: 0, into: &outer) else { return nil }
    var depths = [Float](repeating: 0, count: count)
    for ring in 0..<rings {
      let inset = CGFloat(ring) / scale
      guard rasterize(inset: inset + 1 / scale, into: &inner) else { return nil }
      let scaledValue = Float((frosted ? frostAt(Double(inset + 0.5 / scale)) : lightProfile(from: inset, to: inset + 1 / scale, glow: glow))
                              / 255.0)
      var anyInside = false
      for i in 0..<count {
        let o = outer[i], n = inner[i]
        if n > 0 { anyInside = true }
        if o > n { depths[i] += scaledValue * Float(o - n) }
      }
      swap(&outer, &inner)
      if !anyInside { break }
    }
    return depths
  }

  /// The light across the edge, from Apple's glass on an iPhone button (iOS 27, fitted to its pixel rows): a crisp band
  /// about 1.2 pt deep, brightest at the edge, `(1 − d / 1.2)^1.13`, and a glow over it, `0.384 · e^(−d / 2.63)`, that
  /// fades out between 4.5 and 7.5 pt (half a cosine, so there's no step where it stops), `d` in points from the edge.
  nonisolated static func lightAt(_ depth: Double, glow: Bool = true) -> Double {
    let band = pow(max(0, 1 - depth / 1.2), 1.13)
    guard glow else { return band }
    let fade = depth >= 7.5 ? 0 : depth <= 4.5 ? 1 : 0.5 * (1 + cos(.pi * (depth - 4.5) / 3))
    return band + 0.384 * exp(-depth / 2.63) * fade
  }

  /// Frosted glass's light across the edge: no crisp band, the light spread evenly in from the edge and gone by 6 pt.
  nonisolated static func frostAt(_ depth: Double) -> Double {
    depth >= 6 ? 0 : 0.5 * (1 + cos(.pi * depth / 6))
  }

  /// `lightAt`'s mean from `start` to `end` points in, 1 over the first half point (the first pixel row on a Retina
  /// screen), so the rim's peak is that row's opacity. `glow` false: the band alone, 1 over its own first half point.
  nonisolated static func lightProfile(from start: CGFloat, to end: CGFloat, glow: Bool = true) -> Double {
    mean(Double(start), Double(end), glow: glow) / (glow ? firstHalfPoint : bandFirstHalfPoint)
  }

  private nonisolated static func mean(_ a: Double, _ b: Double, glow: Bool) -> Double {
    guard b > a else { return 0 }
    let samples = 16
    return (0..<samples).reduce(0) { $0 + lightAt(a + (b - a) * (Double($1) + 0.5) / Double(samples), glow: glow) } / Double(samples)
  }

  private nonisolated static let firstHalfPoint = mean(0, 0.5, glow: true)
  private nonisolated static let bandFirstHalfPoint = mean(0, 0.5, glow: false)
}

/// The bottom of a key under a raised face (Rows/Embossed.swift's `KeyEdge`, on Core Animation): on Lazy Search's
/// highlighted row and the selected page rows, from the landing page's keys
/// (half their 3 pt depth). The key's side shows below the face, outside it only (slate 24 % in light, black 55 % in dark:
/// the shape moved `depth` down, cut out by the shape), and a line pressed in along the face's bottom (the foot: black,
/// `EmbossMetrics.keyFootOpacity`; the shape less the shape moved 2 pt up, inside it). In dark the foot is on the page rows
/// only (`darkFoot`); Lazy Search's face stays flat in dark. It goes under the emboss
/// (`Emboss`), which keeps the light along the top and the shadow: `side` sits over the emboss's shadow and under the
/// face, `foot` over the face and under the emboss's light.
///
/// Both are baked pictures, as the emboss's (no mask at rest), one per size, appearance and scale (cached);
/// `update` with what it showed last does nothing.
@MainActor
final class KeyEdge {
  let side = StillLayer()
  let foot = StillLayer()

  /// How far the side shows below the face (`KeyEdge.depth`, the landing page's is 3).
  static let depth: CGFloat = 1.5
  /// How tall the foot is, pressed in along the face's bottom.
  static let footHeight: CGFloat = 2
  /// How far past the shape the pictures reach: the side's depth and its edge's smoothing.
  private static let margin: CGFloat = 3

  private struct Shown: Equatable {
    var rect: CGRect
    var cornerRadius: CGFloat
    var dark: Bool
    var isOn: Bool
    var scale: CGFloat
    var darkFoot: Bool
  }

  private var shown: Shown?

  init() {
    for layer in [side, foot] {
      layer.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull(), "contentsCenter": NSNull(),
                       "contentsScale": NSNull(), "hidden": NSNull()]
    }
  }

  /// Lays it on `rect` (in the layers' superlayer coordinates, top-down), with `cornerRadius`, in `dark` or light, while
  /// `isOn` (`KeyEdge.isOn`: off, nothing is drawn). `scale`: the backing scale. `darkFoot`: the foot in dark too
  /// (`KeyEdge.darkFoot`, the page rows).
  func update(rect: CGRect, cornerRadius: CGFloat, dark: Bool, isOn: Bool, scale: CGFloat, darkFoot: Bool = false) {
    let on = isOn && rect.width > 0 && rect.height > 0 && scale > 0
    let now = Shown(rect: rect, cornerRadius: cornerRadius, dark: dark, isOn: on, scale: scale, darkFoot: darkFoot)
    guard now != shown else { return }
    shown = now
    let footOn = on && (!dark || darkFoot)
    if side.isHidden == on { side.isHidden = !on }
    if foot.isHidden == footOn { foot.isHidden = !footOn }
    guard on else { return }
    // Sized in whole pixels, as the emboss's light: a fractional width isn't stretched by part of a pixel.
    func frame(of slice: Slice) -> CGRect {
      let width = slice.stretchesAcross ? ((rect.width + 2 * Self.margin) * scale).rounded(.up) / scale
        : CGFloat(slice.image.width) / scale
      return CGRect(x: rect.minX - Self.margin, y: rect.minY - Self.margin, width: width, height: CGFloat(slice.image.height) / scale)
    }
    if let slice = Self.slice(.side, size: rect.size, cornerRadius: cornerRadius, dark: dark, scale: scale) {
      if side.contents as AnyObject? !== slice.image { side.contents = slice.image }
      if side.contentsScale != scale { side.contentsScale = scale }
      if side.contentsCenter != slice.center { side.contentsCenter = slice.center }
      side.frame = frame(of: slice)
    } else {
      side.contents = nil
    }
    guard footOn else { return }
    if let slice = Self.slice(.foot, size: rect.size, cornerRadius: cornerRadius, dark: dark, scale: scale) {
      if foot.contents as AnyObject? !== slice.image { foot.contents = slice.image }
      if foot.contentsScale != scale { foot.contentsScale = scale }
      if foot.contentsCenter != slice.center { foot.contentsCenter = slice.center }
      foot.frame = frame(of: slice)
    } else {
      foot.contents = nil
    }
  }

  enum Part: Hashable { case side, foot }

  /// The side's or the foot's picture for a face of `size`, drawn from `margin` past each edge: for a still drawing
  /// that lays the key itself (the setup's app picture, `PreviewKey`).
  static func picture(_ part: Part, size: CGSize, cornerRadius: CGFloat, dark: Bool, scale: CGFloat) -> CGImage? {
    image(part, size: size, cornerRadius: cornerRadius, dark: dark, scale: scale)
  }

  /// How far past the face its pictures reach (`picture`).
  static var pictureMargin: CGFloat { margin }

  private struct Slice {
    var image: CGImage
    var center: CGRect
    var stretchesAcross: Bool
  }

  private struct Key: Hashable {
    var part: Part
    var width: CGFloat
    var height: CGFloat
    var cornerRadius: CGFloat
    var dark: Bool
    var scale: CGFloat
  }

  private static var images: [Key: CGImage] = [:]

  /// E2E: the side (`side`) or the foot drawn whole, and as the slice `update` stretches.
  static func forTesting(side: Bool, size: CGSize, cornerRadius: CGFloat, dark: Bool, scale: CGFloat)
    -> (whole: CGImage?, slice: (image: CGImage, center: CGRect, stretchesAcross: Bool)?) {
    let part: Part = side ? .side : .foot
    let slice = slice(part, size: size, cornerRadius: cornerRadius, dark: dark, scale: scale)
    return (image(part, size: size, cornerRadius: cornerRadius, dark: dark, scale: scale),
            slice.map { ($0.image, $0.center, $0.stretchesAcross) })
  }

  /// Horizontally sliced like `Emboss.shadowSlice`: past the continuous corners every column along the bottom is identical.
  private static func slice(_ part: Part, size: CGSize, cornerRadius: CGFloat, dark: Bool, scale: CGFloat) -> Slice? {
    let zone = (1.52866483 * max(0, cornerRadius)).rounded(.up) + 1
    let sliceW = 2 * zone + 2
    let across = size.width > sliceW
    // The shape's part of a pixel kept, as the light's (`Emboss.lightSample`).
    let sampleW = across ? size.width - ((size.width - sliceW) * scale).rounded(.down) / scale : size.width
    guard let image = image(part, size: CGSize(width: sampleW, height: size.height), cornerRadius: cornerRadius,
                            dark: dark, scale: scale) else { return nil }
    let w = CGFloat(image.width) / scale
    let cap = margin + zone
    let center = CGRect(x: across ? cap / w : 0, y: 0, width: across ? max(0, 1 - 2 * cap / w) : 1, height: 1)
    return Slice(image: image, center: center, stretchesAcross: across)
  }

  /// The side: the shape `depth` down times what's outside the shape (`maskedOutside { shape }`). The foot: the shape
  /// times what's outside the shape 2 pt up (`maskedOutside { shape.offset(y: -2) }`, then `clipShape(shape)`).
  /// `margin` past each edge. An offset goes to whole device pixels (as `Emboss`'s shadow): the side's depth goes to
  /// the nearest pixel.
  private static func image(_ part: Part, size: CGSize, cornerRadius: CGFloat, dark: Bool, scale: CGFloat) -> CGImage? {
    let key = Key(part: part, width: size.width, height: size.height, cornerRadius: cornerRadius, dark: dark, scale: scale)
    if let cached = images[key] { return cached }
    let m = margin
    let pixelsW = Int(((size.width + 2 * m) * scale).rounded(.up)), pixelsH = Int(((size.height + 2 * m) * scale).rounded(.up))
    guard pixelsW > 0, pixelsH > 0 else { return nil }
    let count = pixelsW * pixelsH
    let shape = CGRect(x: m, y: m, width: size.width, height: size.height)
    let graySpace = CGColorSpaceCreateDeviceGray()
    let maskFill = CGColor(gray: 0, alpha: 1)   // color: a mask's coverage
    func coverage(_ rect: CGRect) -> [UInt8]? {
      var mask = [UInt8](repeating: 0, count: count)
      let drawn = mask.withUnsafeMutableBytes { bytes -> Bool in
        guard let context = CGContext(data: bytes.baseAddress, width: pixelsW, height: pixelsH, bitsPerComponent: 8, bytesPerRow: pixelsW,
                                      space: graySpace, bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
        context.translateBy(x: 0, y: CGFloat(pixelsH))
        context.scaleBy(x: scale, y: -scale)
        context.setFillColor(maskFill)
        context.addPath(Shapes.continuous(rect, radius: cornerRadius))
        context.fillPath()
        return true
      }
      return drawn ? mask : nil
    }
    let filled: CGRect, cut: CGRect, color: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)
    switch part {
    case .side:
      filled = shape.offsetBy(dx: 0, dy: (depth * scale).rounded() / scale)
      cut = shape
      color = dark ? (0, 0, 0, 0.55) : (30 / 255, 40 / 255, 70 / 255, 0.24)
    case .foot:
      filled = shape
      cut = shape.offsetBy(dx: 0, dy: -(footHeight * scale).rounded() / scale)
      color = (0, 0, 0, CGFloat(EmbossMetrics.keyFootOpacity(dark: dark)))
    }
    guard let inside = coverage(filled), let outside = coverage(cut) else { return nil }
    var rgba = [UInt8](repeating: 0, count: count * 4)
    let inv255: CGFloat = 1 / 255
    for i in 0..<count {
      let ins = inside[i]
      guard ins > 0 else { continue }
      let out = outside[i]
      guard out < 255 else { continue }
      let alpha = color.a * (CGFloat(ins) * inv255) * (CGFloat(255 - out) * inv255)
      guard alpha > 0 else { continue }
      // Premultiplied.
      rgba[i * 4] = UInt8((color.r * alpha * 255).rounded())
      rgba[i * 4 + 1] = UInt8((color.g * alpha * 255).rounded())
      rgba[i * 4 + 2] = UInt8((color.b * alpha * 255).rounded())
      rgba[i * 4 + 3] = UInt8((alpha * 255).rounded())
    }
    let image = rgba.withUnsafeMutableBytes { bytes -> CGImage? in
      guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(data: bytes.baseAddress, width: pixelsW, height: pixelsH, bitsPerComponent: 8, bytesPerRow: pixelsW * 4,
                                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
      return context.makeImage()
    }
    if let image {
      if images.count >= 64 { images.removeAll() }
      images[key] = image
    }
    return image
  }
}
