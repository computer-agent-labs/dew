import CoreGraphics
import CoreImage

/// Shared bounded cache of horizontally 9-sliced (`contentsCenter`) carved-in card shadows (`CardSlice`): each slice is
/// baked once at the narrowest width that holds both corners, their blurred edges, and a 2 pt stretchable middle, so
/// live sidebar resizing, workspace switches, and folder opens share one picture per row shape instead of running
/// Core Image's Gaussian blur per row and width.
///
/// Slices narrower than both corners plus the stretchable middle fall back to an exact-width cached picture.
@MainActor
public final class CardCarveSlice {
  public static let shared = CardCarveSlice(limit: 64)

  /// A cached carve image with its layer placement (`frame`, in the slice view's coordinates) and `contentsCenter`.
  public struct Slice {
    public let image: CGImage
    public let frame: CGRect
    public let center: CGRect
    public let stretchesAcross: Bool
  }

  /// Every visual parameter that affects the baked carve image.
  public struct Key: Hashable, Sendable {
    public var bakeWidth: CGFloat
    public var height: CGFloat
    public var leftPad: CGFloat
    public var outerTop: CGFloat
    public var outerBottom: CGFloat
    public var top: Bool
    public var bottom: Bool
    public var cornerRadius: CGFloat
    public var dark: Bool
    public var scale: CGFloat
    public var alignedLead: Bool
    var cut: Cut
  }

  /// Five Gaussian sigmas (`5 * 1.6 = 8 pt`), plus stroke half-width (`1.5 pt`) and whole-pixel offset (`<= 1 pt`),
  /// rounded up: past this distance from a corner or vertical edge, horizontal pixels are constant.
  private nonisolated static let edgeBlurMargin: CGFloat = 11
  private nonisolated static let continuousReach: CGFloat = 1.52866483
  private nonisolated static let stretchMiddle: CGFloat = 2
  /// Left margin inside the blur canvas: 2 pt holds the entire 3 pt left stroke (`<= 1.5 pt` past the card's left
  /// edge) when `lead >= 2`, while `lead == 0` keeps `0` so standalone wells clip the left stroke at `x = 0` identically.
  private nonisolated static let maxLeftPad: CGFloat = 2

  private struct Entry {
    let image: CGImage
    var tick: UInt64
  }

  public let limit: Int
  private var entries: [Key: Entry] = [:]
  private var clock: UInt64 = 0

  /// How deep the carve looks: `full` for a field set into a card, `soft` for a folder's pages: a step
  /// down inside the sidebar, but quiet.
  public enum Cut: Hashable, Sendable {
    case full, soft

    /// The shadow's black.
    func ink(dark: Bool) -> Double {
      switch self {
      case .full: dark ? 0.55 : 0.13
      case .soft: dark ? 0.32 : 0.07
      }
    }
  }

  public init(limit: Int = 64) {
    self.limit = max(1, limit)
  }

  public var count: Int { entries.count }

  public func removeAll() {
    entries.removeAll()
  }

  /// Width in points of one unstretched horizontal cap for `cornerRadius`.
  public nonisolated static func capWidth(cornerRadius: CGFloat) -> CGFloat {
    (continuousReach * max(0, cornerRadius) + edgeBlurMargin).rounded(.up)
  }

  /// Minimum card width in points that can stretch horizontally via `contentsCenter`.
  public nonisolated static func sliceWidth(cornerRadius: CGFloat) -> CGFloat {
    2 * capWidth(cornerRadius: cornerRadius) + stretchMiddle
  }

  /// Returns a cached (or freshly baked) 9-sliced carve for a card inside `bounds`, or `nil` when empty.
  public func slice(bounds: CGSize, lead: CGFloat, outerTop: CGFloat, outerBottom: CGFloat, top: Bool, bottom: Bool,
                    cornerRadius: CGFloat, dark: Bool, scale: CGFloat, cut: Cut = .full, blurContext: CIContext) -> Slice? {
    guard bounds.width > 0, bounds.height > 0, bounds.width.isFinite, bounds.height.isFinite,
          scale > 0, scale.isFinite, lead.isFinite, outerTop.isFinite, outerBottom.isFinite,
          cornerRadius.isFinite else { return nil }
    let rectWidth = bounds.width - lead
    let rectHeight = bounds.height - outerTop - outerBottom
    guard rectWidth > 0, rectHeight > 0 else { return nil }

    let r = max(0, cornerRadius)
    let activeR = (top || bottom) ? r : 0
    let alignedLead = lead >= 0 && (lead * scale).rounded() == lead * scale
    let cap = Self.capWidth(cornerRadius: activeR)
    let minStretchWidth = 2 * cap + Self.stretchMiddle
    let stretchesAcross = alignedLead && rectWidth > minStretchWidth
    let bakeWidth: CGFloat
    let leftPad: CGFloat
    let frame: CGRect
    if alignedLead {
      bakeWidth = rectWidth >= minStretchWidth ? minStretchWidth : rectWidth
      leftPad = min(lead, Self.maxLeftPad)
      frame = CGRect(x: lead, y: 0, width: rectWidth, height: bounds.height)
    } else {
      bakeWidth = bounds.width
      leftPad = lead
      frame = CGRect(origin: .zero, size: bounds)
    }

    let key = Key(bakeWidth: Self.normalizeZero(bakeWidth), height: Self.normalizeZero(bounds.height),
                  leftPad: Self.normalizeZero(leftPad), outerTop: Self.normalizeZero(outerTop),
                  outerBottom: Self.normalizeZero(outerBottom), top: top, bottom: bottom,
                  cornerRadius: Self.normalizeZero(activeR), dark: dark, scale: Self.normalizeZero(scale),
                  alignedLead: alignedLead, cut: cut)

    let image: CGImage
    if var cached = entries[key] {
      clock &+= 1
      cached.tick = clock
      entries[key] = cached
      image = cached.image
    } else {
      guard let baked = Self.renderSlice(key: key, blurContext: blurContext) else { return nil }
      if entries.count >= limit, let oldest = entries.min(by: { $0.value.tick < $1.value.tick })?.key {
        entries.removeValue(forKey: oldest)
      }
      clock &+= 1
      entries[key] = Entry(image: baked, tick: clock)
      image = baked
    }

    let center: CGRect
    if stretchesAcross {
      let imageWidthPt = CGFloat(image.width) / scale
      center = CGRect(x: cap / imageWidthPt, y: 0, width: max(0, 1 - 2 * cap / imageWidthPt), height: 1)
    } else {
      center = CGRect(x: 0, y: 0, width: 1, height: 1)
    }
    return Slice(image: image, frame: frame, center: center, stretchesAcross: stretchesAcross)
  }

  private nonisolated static func normalizeZero(_ value: CGFloat) -> CGFloat {
    value == 0 ? 0 : value
  }

  private nonisolated static func renderSlice(key: Key, blurContext: CIContext) -> CGImage? {
    let rectHeight = key.height - key.outerTop - key.outerBottom
    guard rectHeight > 0 else { return nil }
    let open: CGFloat = -8
    let topR = key.top ? key.cornerRadius : 0
    let bottomR = key.bottom ? key.cornerRadius : 0
    let ink = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: key.cut.ink(dark: key.dark))

    let canvasSize: CGSize
    let bakeRect: CGRect
    if key.alignedLead {
      canvasSize = CGSize(width: key.leftPad + key.bakeWidth, height: key.height)
      bakeRect = CGRect(x: key.leftPad, y: key.outerTop, width: key.bakeWidth, height: rectHeight)
    } else {
      canvasSize = CGSize(width: key.bakeWidth, height: key.height)
      bakeRect = CGRect(x: key.leftPad, y: key.outerTop, width: max(0, key.bakeWidth - key.leftPad), height: rectHeight)
    }

    let outlineRect = CGRect(x: bakeRect.minX, y: bakeRect.minY + (key.top ? 0 : open), width: bakeRect.width,
                             height: bakeRect.height - (key.top ? 0 : open) - (key.bottom ? 0 : open))
    let outline = path(outlineRect, top: topR, bottom: bottomR)
    let clip = path(bakeRect, top: topR, bottom: bottomR)
    guard let raw = bake(size: canvasSize, scale: key.scale, outline: outline, clip: clip, ink: ink,
                         blurContext: blurContext) else { return nil }
    guard key.alignedLead, key.leftPad > 0 else { return raw }
    let padPx = Int((key.leftPad * key.scale).rounded())
    let cropWidth = raw.width - padPx
    guard padPx > 0, cropWidth > 0 else { return raw }
    return raw.cropping(to: CGRect(x: padPx, y: 0, width: cropWidth, height: raw.height))
  }

  /// The carve as one picture, in the slice's own top-down points: the outline stroked 3 pt, blurred (`.blur(radius:
  /// 1.6)`: Core Image's Gaussian with the radius as its sigma, see CardShadow), moved (`.offset(x: 0.6, y: 1.1)`, on
  /// whole pixels: 1 right and 1 down at 1x), then cut to the card's shape (`.mask(shape)`, not moved). Pixel sweep, 20
  /// Nov 2026: a Core Graphics shadow blur of twice the radius at the exact offset drew the carve wider and a level
  /// light along the card's top and left edges.
  public nonisolated static func bake(size: CGSize, scale: CGFloat, outline: CGPath, clip: CGPath, ink: CGColor,
                                      blurContext: CIContext) -> CGImage? {
    let w = Int((size.width * scale).rounded(.up)), h = Int((size.height * scale).rounded(.up))
    guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    func context() -> CGContext? {
      guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
      // Points, y down (the slice's own coordinates), the picture's first row at its top.
      c.scaleBy(x: scale, y: scale)
      c.translateBy(x: 0, y: size.height)
      c.scaleBy(x: 1, y: -1)
      return c
    }
    // The stroke, moved by the whole-pixel offset (a blur doesn't care whether it moves before or after).
    guard let sharp = context() else { return nil }
    sharp.translateBy(x: (0.6 * scale).rounded() / scale, y: (1.1 * scale).rounded() / scale)
    sharp.addPath(outline)
    sharp.setLineWidth(3)
    sharp.setStrokeColor(ink)
    sharp.strokePath()
    guard let stroke = sharp.makeImage() else { return nil }
    let extent = CGRect(x: 0, y: 0, width: w, height: h)
    let blurred = CIImage(cgImage: stroke).applyingGaussianBlur(sigma: Double(1.6 * scale))
    guard let soft = blurContext.createCGImage(blurred.cropped(to: extent), from: extent), let out = context() else { return nil }
    out.addPath(clip)
    out.clip()
    // Back to the picture's own pixels (rows top-down, as `makeImage` gave them) to draw the blur unscaled.
    out.translateBy(x: 0, y: size.height)
    out.scaleBy(x: 1 / scale, y: -1 / scale)
    out.draw(soft, in: extent)
    return out.makeImage()
  }

  /// A rect with continuous corners only at the top or the bottom, as `UnevenRoundedRectangle(style: .continuous)`: each
  /// corner as `Shapes.continuous` draws it (it reaches 1.52866 × its radius along each edge), a radius too big for
  /// the rect reduced so the corners fit. Pixel sweep, 20 Nov 2026: circular arcs made the card's corners rounder.
  public nonisolated static func path(_ rect: CGRect, top: CGFloat, bottom: CGFloat) -> CGPath {
    let path = CGMutablePath()
    guard rect.width > 0, rect.height > 0 else { return path }
    let k = continuousReach
    let both = top > 0 && bottom > 0
    let limit = min(rect.width / 2, both ? rect.height / 2 : rect.height) / k
    let t = max(0, min(top, limit)), b = max(0, min(bottom, limit))
    let (minX, minY, maxX, maxY) = (rect.minX, rect.minY, rect.maxX, rect.maxY)
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
    // One corner at `c`, from along `u` (the edge we arrive on, unit vector away from the corner) to along `v`.
    func corner(_ c: CGPoint, _ u: CGVector, _ v: CGVector, _ r: CGFloat) {
      func q(_ a: CGFloat, _ bb: CGFloat) -> CGPoint { p(c.x + (u.dx * a + v.dx * bb) * r, c.y + (u.dy * a + v.dy * bb) * r) }
      guard r > 0 else { path.addLine(to: c); return }
      path.addLine(to: q(k, 0))
      path.addCurve(to: q(0.63149606, 0.07491100), control1: q(1.08849323, 0), control2: q(0.86840689, 0))
      path.addCurve(to: q(0.07491100, 0.63149606), control1: q(0.37282392, 0.16906933), control2: q(0.16906933, 0.37282392))
      path.addCurve(to: q(0, k), control1: q(0, 0.86840689), control2: q(0, 1.08849323))
    }
    path.move(to: p(maxX, (minY + maxY) / 2))
    corner(p(maxX, maxY), CGVector(dx: 0, dy: -1), CGVector(dx: -1, dy: 0), b)
    corner(p(minX, maxY), CGVector(dx: 1, dy: 0), CGVector(dx: 0, dy: -1), b)
    corner(p(minX, minY), CGVector(dx: 0, dy: 1), CGVector(dx: 1, dy: 0), t)
    corner(p(maxX, minY), CGVector(dx: -1, dy: 0), CGVector(dx: 0, dy: 1), t)
    path.closeSubpath()
    return path
  }
}
