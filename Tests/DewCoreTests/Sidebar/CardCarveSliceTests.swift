import CoreGraphics
import CoreImage
import XCTest
@testable import DewCore

@MainActor
final class CardCarveSliceTests: XCTestCase {
  private static let blurContext: CIContext = {
    let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    return CIContext(options: [.workingColorSpace: srgb, .outputColorSpace: srgb])
  }()

  func testNineSliceMatchesFullBakePixelForPixel() throws {
    struct Case {
      let name: String
      let bounds: CGSize
      let lead: CGFloat
      let outerTop: CGFloat
      let outerBottom: CGFloat
      let top: Bool
      let bottom: Bool
      let cornerRadius: CGFloat
    }

    let cases: [Case] = [
      Case(name: "folder-top", bounds: CGSize(width: 260, height: 40), lead: 26, outerTop: 3, outerBottom: 0,
           top: true, bottom: false, cornerRadius: 14),
      Case(name: "folder-middle", bounds: CGSize(width: 260, height: 36), lead: 26, outerTop: 0, outerBottom: 0,
           top: false, bottom: false, cornerRadius: 14),
      Case(name: "folder-bottom", bounds: CGSize(width: 260, height: 49), lead: 26, outerTop: 0, outerBottom: 12,
           top: false, bottom: true, cornerRadius: 14),
      Case(name: "folder-single", bounds: CGSize(width: 260, height: 53), lead: 26, outerTop: 3, outerBottom: 12,
           top: true, bottom: true, cornerRadius: 14),
      Case(name: "favorites-well", bounds: CGSize(width: 180, height: 38), lead: 0, outerTop: 0, outerBottom: 0,
           top: true, bottom: true, cornerRadius: 10),
      Case(name: "search-well", bounds: CGSize(width: 420, height: 46), lead: 0, outerTop: 0, outerBottom: 0,
           top: true, bottom: true, cornerRadius: 14),
    ]

    let cache = CardCarveSlice(limit: 64)
    for dark in [false, true] {
      for scale in [CGFloat(1), CGFloat(2)] {
        for item in cases {
          let slice = try XCTUnwrap(
            cache.slice(bounds: item.bounds, lead: item.lead, outerTop: item.outerTop, outerBottom: item.outerBottom,
                        top: item.top, bottom: item.bottom, cornerRadius: item.cornerRadius, dark: dark, scale: scale,
                        blurContext: Self.blurContext),
            "\(item.name) dark=\(dark) scale=\(scale)"
          )
          XCTAssertTrue(slice.stretchesAcross, "\(item.name) should stretch horizontally")
          XCTAssertEqual(slice.frame, CGRect(x: item.lead, y: 0, width: item.bounds.width - item.lead, height: item.bounds.height))

          // Every stretched middle column must be strictly identical (0-level diff), proving the caps isolate all corners
          // and vertical edge blurs from the stretch band.
          XCTAssertEqual(maxStretchBandColumnDifference(slice: slice), 0,
                         "\(item.name) dark=\(dark) scale=\(scale) stretch band is not horizontally uniform")

          let reference = try XCTUnwrap(fullBakeReference(bounds: item.bounds, lead: item.lead, outerTop: item.outerTop,
                                                          outerBottom: item.outerBottom, top: item.top, bottom: item.bottom,
                                                          cornerRadius: item.cornerRadius, dark: dark, scale: scale))
          // Core Graphics Float32 corner rasterization / Core Image Metal FP16 rounding across wide translations (e.g.
          // 840 px at 2x) can flip an antialiased boundary pixel by 1 LSB (1/255).
          let diff = maxChannelDifference(slice: slice, bounds: item.bounds, scale: scale, reference: reference)
          XCTAssertLessThanOrEqual(diff, 1, "\(item.name) dark=\(dark) scale=\(scale) differed by \(diff) levels")
        }
      }
    }
  }

  /// A folder's soft carve and a field's full one are two pictures, the soft one lighter, for the same shape.
  func testASoftCutIsItsOwnLighterPicture() throws {
    let cache = CardCarveSlice(limit: 64)
    func shadow(_ cut: CardCarveSlice.Cut, dark: Bool) throws -> Int {
      let slice = try XCTUnwrap(cache.slice(bounds: CGSize(width: 240, height: 40), lead: 0, outerTop: 0, outerBottom: 0, top: true,
                                            bottom: true, cornerRadius: 14, dark: dark, scale: 2, cut: cut, blurContext: Self.blurContext))
      let data = try XCTUnwrap(slice.image.dataProvider?.data as Data?)
      return data.enumerated().reduce(0) { $1.offset % 4 == 3 ? $0 + Int($1.element) : $0 }
    }
    for dark in [false, true] {
      XCTAssertLessThan(try shadow(.soft, dark: dark), try shadow(.full, dark: dark) * 3 / 4)
    }
    XCTAssertEqual(cache.count, 4)
  }

  func testSharedCacheReusesSliceAcrossWidths() throws {
    let cache = CardCarveSlice(limit: 64)
    var firstImage: CGImage?
    for width in [CGFloat(160), 200, 240, 280, 360, 480] {
      let slice = try XCTUnwrap(
        cache.slice(bounds: CGSize(width: width, height: 40), lead: 26, outerTop: 3, outerBottom: 0,
                    top: true, bottom: false, cornerRadius: 14, dark: false, scale: 2, blurContext: Self.blurContext)
      )
      XCTAssertTrue(slice.stretchesAcross)
      XCTAssertEqual(slice.frame, CGRect(x: 26, y: 0, width: width - 26, height: 40))
      if let firstImage {
        XCTAssertTrue(slice.image === firstImage, "width \(width) should reuse cached CGImage")
      } else {
        firstImage = slice.image
      }
    }
    XCTAssertEqual(cache.count, 1)

    // Changing dark mode, corner radius, or lead==0 vs lead>=2 must produce distinct cached images.
    let darkSlice = try XCTUnwrap(
      cache.slice(bounds: CGSize(width: 260, height: 40), lead: 26, outerTop: 3, outerBottom: 0,
                  top: true, bottom: false, cornerRadius: 14, dark: true, scale: 2, blurContext: Self.blurContext)
    )
    XCTAssertFalse(darkSlice.image === firstImage)

    let radiusSlice = try XCTUnwrap(
      cache.slice(bounds: CGSize(width: 260, height: 40), lead: 26, outerTop: 3, outerBottom: 0,
                  top: true, bottom: false, cornerRadius: 10, dark: false, scale: 2, blurContext: Self.blurContext)
    )
    XCTAssertFalse(radiusSlice.image === firstImage)

    let zeroLeadSlice = try XCTUnwrap(
      cache.slice(bounds: CGSize(width: 260, height: 40), lead: 0, outerTop: 3, outerBottom: 0,
                  top: true, bottom: false, cornerRadius: 14, dark: false, scale: 2, blurContext: Self.blurContext)
    )
    XCTAssertFalse(zeroLeadSlice.image === firstImage)
    XCTAssertEqual(cache.count, 4)
  }

  func testNarrowFallbackUsesExactWidthAndMatchesFullBake() throws {
    let cache = CardCarveSlice(limit: 64)
    let narrowCases: [(bounds: CGSize, lead: CGFloat, cornerRadius: CGFloat)] = [
      (CGSize(width: 38, height: 38), 0, 10),   // 1-tile favorites well (< 56 pt slice width)
      (CGSize(width: 60, height: 40), 26, 14),  // 34 pt wide folder card (< 68 pt slice width)
    ]

    for (bounds, lead, r) in narrowCases {
      let slice = try XCTUnwrap(
        cache.slice(bounds: bounds, lead: lead, outerTop: 0, outerBottom: 0, top: true, bottom: true,
                    cornerRadius: r, dark: true, scale: 2, blurContext: Self.blurContext)
      )
      XCTAssertFalse(slice.stretchesAcross)
      XCTAssertEqual(slice.center, CGRect(x: 0, y: 0, width: 1, height: 1))
      let reference = try XCTUnwrap(fullBakeReference(bounds: bounds, lead: lead, outerTop: 0, outerBottom: 0,
                                                      top: true, bottom: true, cornerRadius: r, dark: true, scale: 2))
      XCTAssertEqual(maxChannelDifference(slice: slice, bounds: bounds, scale: 2, reference: reference), 0)
    }
  }

  func testBoundedLRUEviction() throws {
    let cache = CardCarveSlice(limit: 3)
    func fetch(height: CGFloat) throws -> CGImage {
      try XCTUnwrap(
        cache.slice(bounds: CGSize(width: 240, height: height), lead: 26, outerTop: 0, outerBottom: 0,
                    top: false, bottom: false, cornerRadius: 14, dark: false, scale: 2,
                    blurContext: Self.blurContext)?.image
      )
    }

    let img36 = try fetch(height: 36)
    let img40 = try fetch(height: 40)
    _ = try fetch(height: 44)
    XCTAssertEqual(cache.count, 3)

    // Touch height 36 so height 40 becomes least recently used.
    XCTAssertTrue(try fetch(height: 36) === img36)
    _ = try fetch(height: 48)
    XCTAssertEqual(cache.count, 3)
    XCTAssertTrue(try fetch(height: 36) === img36)
    XCTAssertFalse(try fetch(height: 40) === img40, "LRU entry (height 40) should have been evicted")
    XCTAssertEqual(cache.count, 3)
  }

  // MARK: Helpers

  private func fullBakeReference(bounds: CGSize, lead: CGFloat, outerTop: CGFloat, outerBottom: CGFloat,
                                 top: Bool, bottom: Bool, cornerRadius: CGFloat, dark: Bool, scale: CGFloat) -> CGImage? {
    let rect = CGRect(x: lead, y: outerTop, width: max(0, bounds.width - lead),
                      height: max(0, bounds.height - outerTop - outerBottom))
    let open: CGFloat = -8
    let outlineRect = CGRect(x: rect.minX, y: rect.minY + (top ? 0 : open), width: rect.width,
                             height: rect.height - (top ? 0 : open) - (bottom ? 0 : open))
    let topR = top ? cornerRadius : 0
    let bottomR = bottom ? cornerRadius : 0
    let ink = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: dark ? 0.55 : 0.13)
    return CardCarveSlice.bake(size: bounds, scale: scale,
                               outline: CardCarveSlice.path(outlineRect, top: topR, bottom: bottomR),
                               clip: CardCarveSlice.path(rect, top: topR, bottom: bottomR),
                               ink: ink, blurContext: Self.blurContext)
  }

  /// Maximum channel difference between columns inside the horizontal stretch band of `slice`.
  private func maxStretchBandColumnDifference(slice: CardCarveSlice.Slice) -> Int {
    guard slice.stretchesAcross else { return 0 }
    let w = slice.image.width, h = slice.image.height
    let pixels = rgbaPixels(of: slice.image)
    let x0 = Int((slice.center.minX * CGFloat(w)).rounded())
    let x1 = Int((slice.center.maxX * CGFloat(w)).rounded())
    guard x0 < x1, x1 <= w else { return 0 }
    var maxDiff = 0
    for y in 0..<h {
      let base = (y * w + x0) * 4
      for x in (x0 + 1)..<x1 {
        let off = (y * w + x) * 4
        for c in 0..<4 {
          maxDiff = max(maxDiff, abs(Int(pixels[base + c]) - Int(pixels[off + c])))
        }
      }
    }
    return maxDiff
  }

  /// Compares `slice` expanded horizontally by its `contentsCenter` inside `bounds` against `reference` pixel by pixel.
  private func maxChannelDifference(slice: CardCarveSlice.Slice, bounds: CGSize, scale: CGFloat, reference: CGImage) -> Int {
    let refW = reference.width, refH = reference.height
    let refPixels = rgbaPixels(of: reference)
    let slicePixels = rgbaPixels(of: slice.image)
    let sliceW = slice.image.width, sliceH = slice.image.height
    XCTAssertEqual(sliceH, refH)

    let originX = Int((slice.frame.minX * scale).rounded())
    let frameW = Int((slice.frame.width * scale).rounded())
    let leftCapPx = slice.stretchesAcross ? Int((slice.center.minX * CGFloat(sliceW)).rounded()) : sliceW
    let rightCapPx = slice.stretchesAcross ? Int(((1 - slice.center.maxX) * CGFloat(sliceW)).rounded()) : 0
    let stretchColPx = min(leftCapPx, sliceW - 1)

    var maxDiff = 0
    for y in 0..<refH {
      for x in 0..<refW {
        let refOffset = (y * refW + x) * 4
        let sr, sg, sb, sa: UInt8
        if x < originX || x >= originX + frameW {
          (sr, sg, sb, sa) = (0, 0, 0, 0)
        } else {
          let lx = x - originX
          let srcX: Int
          if !slice.stretchesAcross {
            srcX = min(lx, sliceW - 1)
          } else if lx < leftCapPx {
            srcX = lx
          } else if lx >= frameW - rightCapPx {
            srcX = sliceW - (frameW - lx)
          } else {
            srcX = stretchColPx
          }
          let sliceOffset = (y * sliceW + srcX) * 4
          sr = slicePixels[sliceOffset]
          sg = slicePixels[sliceOffset + 1]
          sb = slicePixels[sliceOffset + 2]
          sa = slicePixels[sliceOffset + 3]
        }
        maxDiff = max(maxDiff, abs(Int(refPixels[refOffset]) - Int(sr)))
        maxDiff = max(maxDiff, abs(Int(refPixels[refOffset + 1]) - Int(sg)))
        maxDiff = max(maxDiff, abs(Int(refPixels[refOffset + 2]) - Int(sb)))
        maxDiff = max(maxDiff, abs(Int(refPixels[refOffset + 3]) - Int(sa)))
      }
    }
    return maxDiff
  }

  private func rgbaPixels(of image: CGImage) -> [UInt8] {
    let w = image.width, h = image.height
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return bytes }
    bytes.withUnsafeMutableBytes { buf in
      if let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                             space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
      }
    }
    return bytes
  }
}
