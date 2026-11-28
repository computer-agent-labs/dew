#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit

/// How legible text under a glass surface is, from window captures (`UIGlassLegibilityTests`).
///
/// The text under the surface is the ink fixture (`Tests/Fixtures/glass/ink.html`: a page, and the sidebar rows' titles)
/// shown (`ink`) and hidden (`blank`), with nothing else changed. In the surface's rect the two captures differ only by
/// what the surface lets through of the text. That difference's fine detail (its edge energy: the mean step between
/// neighbouring device pixels, in luminance) is what reads as letters; a blur leaves almost none of it. It's divided by
/// the same measure with no surface over the same rect (`reference`), so the result is the share of the text's detail
/// that shows through: about the fill's complement for a clear glass (35 % light, 15 % dark), a few % for Apple's or
/// our live glass, 0 for a surface that hides what's under it.
struct E2EGlassLegibility {
  /// Luminance (0…255) of a window-coordinates rect (bottom-left origin) cut out of a capture of that window.
  struct Plane {
    let width: Int
    let height: Int
    let values: [Double]

    /// `minPixels`: the fewest device pixels each side may have (edge energy needs a few; a mean of a thin strip beside
    /// a shape, 2 pt on a 1x screen, needs 1).
    @MainActor
    init?(_ image: CGImage, _ rect: NSRect, windowHeight: CGFloat, scale: CGFloat, minPixels: CGFloat = 4) {
      let px = CGRect(x: rect.minX * scale, y: (windowHeight - rect.maxY) * scale, width: rect.width * scale,
                      height: rect.height * scale).integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
      guard !px.isEmpty, px.width >= minPixels, px.height >= minPixels, let crop = image.cropping(to: px),
            let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
      let w = Int(px.width), h = Int(px.height)
      var buf = [UInt8](repeating: 0, count: w * h * 4)
      let ok = buf.withUnsafeMutableBytes { raw -> Bool in
        guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
        return true
      }
      guard ok else { return nil }
      width = w
      height = h
      values = (0..<(w * h)).map { i in 0.2126 * Double(buf[i * 4]) + 0.7152 * Double(buf[i * 4 + 1]) + 0.0722 * Double(buf[i * 4 + 2]) }
    }
  }

  /// The mean step between neighbouring pixels of `a − b` (both the same rect): the fine detail that differs.
  static func edgeEnergy(_ a: Plane, _ b: Plane) -> Double? {
    guard a.width == b.width, a.height == b.height, a.width > 1, a.height > 1 else { return nil }
    let w = a.width, h = a.height
    var sum = 0.0
    var n = 0
    for y in 0..<(h - 1) {
      for x in 0..<(w - 1) {
        let i = y * w + x
        let d = a.values[i] - b.values[i]
        let dx = (a.values[i + 1] - b.values[i + 1]) - d
        let dy = (a.values[i + w] - b.values[i + w]) - d
        sum += abs(dx) + abs(dy)
        n += 1
      }
    }
    return n == 0 ? nil : sum / Double(n)
  }

  /// The mean absolute difference of `a − b` (how much the hidden text changes the surface at all, blurred or not).
  static func meanDifference(_ a: Plane, _ b: Plane) -> Double? {
    guard a.width == b.width, a.height == b.height, !a.values.isEmpty else { return nil }
    return zip(a.values, b.values).reduce(0) { $0 + abs($1.0 - $1.1) } / Double(a.values.count)
  }

  /// The share of the text's fine detail that shows through the surface (see the type's comment).
  static func throughShare(surfaceInk: Plane, surfaceBlank: Plane, referenceInk: Plane, referenceBlank: Plane) -> (share: Double, through: Double, reference: Double)? {
    guard let through = edgeEnergy(surfaceInk, surfaceBlank), let reference = edgeEnergy(referenceInk, referenceBlank), reference > 0.5 else { return nil }
    return (through / reference, through, reference)
  }

  /// The most of the text's detail a surface may let through. Calibrated on Apple's glass (the same table, captures on
  /// a test Mac, 2026-11-17): Apple's nested glass lets through at most `appleMax`; a
  /// clear glass over the rows lets through its fill's complement, 15 % (dark) or more. The limit sits between, nearer
  /// Apple's.
  static let limit = 0.06
}
