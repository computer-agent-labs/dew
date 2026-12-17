import AppKit
import XCTest
@testable import DewCore

@MainActor
final class FaviconSaturationCacheTests: XCTestCase {
  func testSharedCacheReusesSaturatedCGImageAcrossLookups() throws {
    let cache = FaviconSaturationCache(imageLimit: 64, keyedLimit: 16)
    let image = makeSolidNSImage(r: 220, g: 40, b: 30, a: 255, size: 16)

    let first = try XCTUnwrap(cache.saturated(image, slotPixels: 30, saturation: 0.2))
    let second = try XCTUnwrap(cache.saturated(image, slotPixels: 30, saturation: 0.2))
    XCTAssertTrue(first === second, "repeated lookups for the same NSImage must return the cached CGImage")
    XCTAssertEqual(cache.imageCount, 1)

    let active = try XCTUnwrap(cache.saturated(image, slotPixels: 30, saturation: 1.1))
    XCTAssertFalse(active === first)
    XCTAssertEqual(cache.imageCount, 2)

    let largerSlot = try XCTUnwrap(cache.saturated(image, slotPixels: 34, saturation: 0.2))
    XCTAssertFalse(largerSlot === first)
    XCTAssertEqual(cache.imageCount, 3)
  }

  func testWeakKeyDoesNotRetainAndPreventsStaleCollisions() throws {
    let cache = FaviconSaturationCache(imageLimit: 64, keyedLimit: 16)
    weak var weakImage: NSImage?

    autoreleasepool {
      let ephemeral = makeSolidNSImage(r: 255, g: 0, b: 0, a: 255, size: 16)
      weakImage = ephemeral
      XCTAssertNotNil(cache.saturated(ephemeral, slotPixels: 30, saturation: 0.2))
      XCTAssertEqual(cache.imageCount, 1)
    }
    XCTAssertNil(weakImage, "cache must not strongly retain source NSImage instances")

    cache.pruneDeadImages()
    XCTAssertEqual(cache.imageCount, 0)

    // Repeatedly allocate and drop distinct solid-color NSImages so freed addresses can be reused; every lookup must
    // return the saturated pixels for the current image, never a stale cached entry.
    let palette: [(UInt8, UInt8, UInt8)] = [
      (255, 0, 0), (0, 255, 0), (0, 0, 255), (255, 255, 0),
      (255, 0, 255), (0, 255, 255), (240, 120, 20), (30, 180, 240),
    ]
    for round in 0..<4 {
      for (r, g, b) in palette {
        try autoreleasepool {
          let current = makeSolidNSImage(r: r, g: g, b: b, a: 255, size: 16)
          let result = try XCTUnwrap(cache.saturated(current, slotPixels: 30, saturation: 0.2))
          let got = firstPixel(of: result)
          let expected = expectedSaturated(r: r, g: g, b: b, a: 255, saturation: 0.2)
          XCTAssertEqual(got, expected, "round \(round) color (\(r),\(g),\(b)) returned stale pixels")
        }
      }
    }
  }

  func testStringKeyedSharingAndScaleSeparation() throws {
    let cache = FaviconSaturationCache(imageLimit: 64, keyedLimit: 16)
    let source = try XCTUnwrap(makeCGImage(pixels: [200, 80, 40, 255], width: 1, height: 1))
    var calls = 0

    let a = try XCTUnwrap(cache.saturated(key: "mark default 15 light", scale: 2, saturation: 0.2) {
      calls += 1
      return source
    })
    let b = try XCTUnwrap(cache.saturated(key: "mark default 15 light", scale: 2, saturation: 0.2) {
      calls += 1
      return source
    })
    XCTAssertTrue(a === b)
    XCTAssertEqual(calls, 1)

    // Different scale misses and caches separately.
    _ = try XCTUnwrap(cache.saturated(key: "mark default 15 light", scale: 1, saturation: 0.2) {
      calls += 1
      return source
    })
    XCTAssertEqual(calls, 2)

    // Different saturation misses and caches separately.
    _ = try XCTUnwrap(cache.saturated(key: "mark default 15 light", scale: 2, saturation: 1.1) {
      calls += 1
      return source
    })
    XCTAssertEqual(calls, 3)
    XCTAssertEqual(cache.keyedCount, 3)
  }

  func testBoundedLRUEvictionForImageAndKeyedCaches() throws {
    let cache = FaviconSaturationCache(imageLimit: 3, keyedLimit: 2)
    let images = [
      makeSolidNSImage(r: 255, g: 0, b: 0, a: 255, size: 8),
      makeSolidNSImage(r: 0, g: 255, b: 0, a: 255, size: 8),
      makeSolidNSImage(r: 0, g: 0, b: 255, a: 255, size: 8),
      makeSolidNSImage(r: 255, g: 255, b: 0, a: 255, size: 8),
    ]

    let res0 = try XCTUnwrap(cache.saturated(images[0], slotPixels: 16, saturation: 0.2))
    let res1 = try XCTUnwrap(cache.saturated(images[1], slotPixels: 16, saturation: 0.2))
    _ = try XCTUnwrap(cache.saturated(images[2], slotPixels: 16, saturation: 0.2))
    XCTAssertEqual(cache.imageCount, 3)

    // Touch image 0 so image 1 becomes least recently used.
    XCTAssertTrue(try XCTUnwrap(cache.saturated(images[0], slotPixels: 16, saturation: 0.2)) === res0)
    _ = try XCTUnwrap(cache.saturated(images[3], slotPixels: 16, saturation: 0.2))
    XCTAssertEqual(cache.imageCount, 3)
    XCTAssertTrue(try XCTUnwrap(cache.saturated(images[0], slotPixels: 16, saturation: 0.2)) === res0)
    XCTAssertFalse(try XCTUnwrap(cache.saturated(images[1], slotPixels: 16, saturation: 0.2)) === res1)

    // Keyed cache LRU bound.
    let cg = try XCTUnwrap(makeCGImage(pixels: [120, 60, 200, 255], width: 1, height: 1))
    var k0Calls = 0, k1Calls = 0
    _ = cache.saturated(key: "k0", scale: 2, saturation: 0.2) { k0Calls += 1; return cg }
    _ = cache.saturated(key: "k1", scale: 2, saturation: 0.2) { k1Calls += 1; return cg }
    _ = cache.saturated(key: "k0", scale: 2, saturation: 0.2) { k0Calls += 1; return cg }
    _ = cache.saturated(key: "k2", scale: 2, saturation: 0.2) { cg }
    XCTAssertEqual(cache.keyedCount, 2)
    _ = cache.saturated(key: "k0", scale: 2, saturation: 0.2) { k0Calls += 1; return cg }
    _ = cache.saturated(key: "k1", scale: 2, saturation: 0.2) { k1Calls += 1; return cg }
    XCTAssertEqual(k0Calls, 1, "recently used keyed entry k0 must stay cached")
    XCTAssertEqual(k1Calls, 2, "LRU keyed entry k1 must be evicted")
  }

  func testSaturationMathMatchesRec709Spec() throws {
    let input: [UInt8] = [
      255, 0, 0, 255,       // opaque pure red
      200, 100, 50, 255,    // opaque mid-tone color
      128, 0, 0, 128,       // premultiplied 50% red
      0, 0, 0, 0,           // fully transparent
    ]
    let source = try XCTUnwrap(makeCGImage(pixels: input, width: 4, height: 1))

    for amount in [CGFloat(0), 0.2, 1.0, 1.1] {
      let out = try XCTUnwrap(FaviconSaturationCache.saturate(source, by: amount))
      let got = allPixels(of: out)
      for i in 0..<4 {
        let base = i * 4
        let expected = expectedSaturated(r: input[base], g: input[base + 1], b: input[base + 2], a: input[base + 3],
                                         saturation: amount)
        XCTAssertEqual(Array(got[base..<(base + 4)]), expected, "pixel \(i) at saturation \(amount)")
      }
    }
  }

  // MARK: Helpers

  private func makeSolidNSImage(r: UInt8, g: UInt8, b: UInt8, a: UInt8, size: Int) -> NSImage {
    var pixels = [UInt8](repeating: 0, count: size * size * 4)
    for i in stride(from: 0, to: pixels.count, by: 4) {
      pixels[i] = r
      pixels[i + 1] = g
      pixels[i + 2] = b
      pixels[i + 3] = a
    }
    let cg = makeCGImage(pixels: pixels, width: size, height: size)!
    return NSImage(cgImage: cg, size: NSSize(width: size, height: size))
  }

  private func makeCGImage(pixels: [UInt8], width: Int, height: Int) -> CGImage? {
    var copy = pixels
    guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    return copy.withUnsafeMutableBytes { buf -> CGImage? in
      guard let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
      return ctx.makeImage()
    }
  }

  private func firstPixel(of image: CGImage) -> [UInt8] {
    Array(allPixels(of: image).prefix(4))
  }

  private func allPixels(of image: CGImage) -> [UInt8] {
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

  private func expectedSaturated(r: UInt8, g: UInt8, b: UInt8, a: UInt8, saturation: CGFloat) -> [UInt8] {
    guard a > 0 else { return [0, 0, 0, 0] }
    let af = Float(a) / 255
    let rf = min(1, Float(r) / 255 / af)
    let gf = min(1, Float(g) / 255 / af)
    let bf = min(1, Float(b) / 255 / af)
    let s = Float(saturation)
    let luma = 0.2125 * rf + 0.7154 * gf + 0.0721 * bf
    let nr = UInt8((max(0, min(1, luma + s * (rf - luma))) * af * 255).rounded())
    let ng = UInt8((max(0, min(1, luma + s * (gf - luma))) * af * 255).rounded())
    let nb = UInt8((max(0, min(1, luma + s * (bf - luma))) * af * 255).rounded())
    return [nr, ng, nb, a]
  }
}
