import CoreGraphics
import CoreImage
import Foundation
import simd
import XCTest
@testable import DewCore

/// Colour set `c3`'s desktop picture, glazed by Core Image (`MaxGlassWallpaper.glaze`, `MaxGlassSpatial.Picture`): a
/// solid colour lands on its CPU stand-in (`flat`), including colours whose light cubes step past 0…1 (the encoding
/// that keeps Core Image's cube clamp out); a step keeps the sharp core and the wide tail where the fit put them; the
/// non-key look is `c2`'s byte for byte; the app renderer's half-float steps draw as Core Image's default.
/// Runs with `make test` (and the lab's `make test GLASS=lab`).
final class MaxGlassSpatialGlazeTests: XCTestCase {
  private let space = CGColorSpace(name: CGColorSpace.sRGB)!
  /// The app's renderer (`MaxGlassWallpaper.makeContext`), one per test.
  private lazy var renderer = MaxGlassWallpaper.makeContext(for: space)

  /// Solid colours: greys, near-white and saturated ones. In light, near-white, yellow, blue, red and green take a
  /// cube past 0…1 before the mix (checked below), where a clamp would move them 20-66 of 255.
  private let solids: [SIMD3<UInt8>] = [[250, 250, 250], [255, 255, 255], [250, 220, 40], [255, 230, 0], [255, 255, 0],
                                        [20, 60, 230], [0, 40, 255], [230, 30, 30], [40, 200, 90], [128, 128, 128],
                                        [10, 10, 10], [0, 0, 0]]

  private func picture(dark: Bool) -> MaxGlassSpatial.Picture {
    MaxGlassSpatial.picture(dark: dark, key: true, .run4Spatial)!
  }

  // MARK: Images

  /// An sRGB image `width`×`height`, each pixel's bytes from `pixel(x, y)` (x from the left, y from the top).
  private func image(_ width: Int, _ height: Int, _ pixel: (Int, Int) -> SIMD3<UInt8>) throws -> CGImage {
    let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let p = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
    for y in 0..<height {
      for x in 0..<width {
        let c = pixel(x, y), i = (y * width + x) * 4
        (p[i], p[i + 1], p[i + 2], p[i + 3]) = (c.x, c.y, c.z, 255)
      }
    }
    return try XCTUnwrap(ctx.makeImage())
  }

  /// An image's RGBA bytes, rows from the top, in `space` (the glaze's own: no conversion).
  private func bytes(_ image: CGImage) throws -> [UInt8] {
    let ctx = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let p = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
    return Array(UnsafeBufferPointer(start: p, count: image.width * image.height * 4))
  }

  private func rgb(_ b: [UInt8], _ x: Int, _ y: Int, width: Int) -> SIMD3<Double> {
    let i = (y * width + x) * 4
    return SIMD3(Double(b[i]), Double(b[i + 1]), Double(b[i + 2])) / 255
  }

  /// Gradients under a checkerboard of 8 px squares: edges and every level, for byte compares.
  private func varied() throws -> CGImage {
    try image(96, 64) { x, y in
      [UInt8(x * 255 / 95), UInt8(y * 255 / 63), (x / 8 + y / 8) % 2 == 0 ? 230 : 25]
    }
  }

  // MARK: Tests

  /// A blurred solid is the same solid, so the glazed picture is the cubes' flat colour (`flat`, the stand-in a solid
  /// desktop shows while it glazes) within 2 of 255, in dark (one cube after the mix) and light (a cube per blur).
  func testASolidColourGlazesToItsFlatColour() throws {
    var pastTheCube = 0
    for dark in [true, false] {
      let look = picture(dark: dark)
      for solid in solids {
        let input = try image(32, 32) { _, _ in solid }
        let made = try XCTUnwrap(MaxGlassWallpaper.glaze(input, dark: dark, key: true, colour: .run4Spatial, space: space,
                                                         context: renderer))
        XCTAssertEqual([made.width, made.height], [32, 32])
        let got = try rgb(bytes(made), 16, 16, width: 32)
        let colour = SIMD3<Double>(Double(solid.x), Double(solid.y), Double(solid.z)) / 255
        let want = look.flat(colour)
        for c in 0..<3 {
          XCTAssertEqual(got[c], want[c], accuracy: 2.0 / 255, "dark \(dark) \(solid) channel \(c)")
        }
        let cubed = look.cubes.map { MaxGlassSpatial.lookUp($0, colour) }
        if !dark, cubed.contains(where: { simd_reduce_min($0) < 0 || simd_reduce_max($0) > 1 }) { pastTheCube += 1 }
      }
    }
    // The light colours that leave 0…1 inside a cube are what the encoding is for: a clamp there would show.
    XCTAssertGreaterThanOrEqual(pastTheCube, 6)
  }

  /// A step from one colour to another: the glazed profile across it follows the fit's two blurs (the core σ to the
  /// near side, the tail σ at its weight), within 8 of 255; the two blurs swapped would be 20 or more off somewhere.
  func testAStepKeepsTheCoreAndTheTail() throws {
    let width = 512, a: SIMD3<UInt8> = [30, 60, 90], b: SIMD3<UInt8> = [230, 200, 170]
    let input = try image(width, 8) { x, _ in x < width / 2 ? a : b }
    let lo = SIMD3<Double>(Double(a.x), Double(a.y), Double(a.z)) / 255
    let hi = SIMD3<Double>(Double(b.x), Double(b.y), Double(b.z)) / 255
    for dark in [true, false] {
      let look = picture(dark: dark)
      let sigmas = look.sigmas.map { $0 * Double(MaxGlassWallpaper.resolution) }
      // The fit's picture at `d` px from the step (a pixel's centre), with the blurs' widths `s`.
      func model(_ d: Double, _ s: [Double]) -> SIMD3<Double> {
        let blurred = s.map { lo + (hi - lo) * (0.5 * (1 + erf(d / ($0 * 2.0.squareRoot())))) }
        let w = look.weight
        let out = look.separate
          ? (1 - w) * MaxGlassSpatial.lookUp(look.cubes[0], blurred[0]) + w * MaxGlassSpatial.lookUp(look.cubes[1], blurred[1])
          : MaxGlassSpatial.lookUp(look.cubes[0], (1 - w) * blurred[0] + w * blurred[1])
        return simd_clamp(out, .zero, .one)
      }
      let made = try XCTUnwrap(MaxGlassWallpaper.glaze(input, dark: dark, key: true, colour: .run4Spatial, space: space,
                                                         context: renderer))
      let got = try bytes(made)
      var swapped = 0.0
      for d in [-30, -15, -8, 8, 15, 30] {
        let x = width / 2 + d, at = Double(d) + 0.5
        let want = model(at, sigmas), pixel = rgb(got, x, 4, width: width)
        for c in 0..<3 { XCTAssertEqual(pixel[c], want[c], accuracy: 8.0 / 255, "dark \(dark) d \(d) channel \(c)") }
        swapped = max(swapped, simd_reduce_max(simd_abs(model(at, Array(sigmas.reversed())) - want)))
      }
      XCTAssertGreaterThan(swapped, 20.0 / 255, "dark \(dark): the step tells the blurs apart")
    }
  }

  /// `c3`'s non-key look is `c2`'s, byte for byte, and the picture book keeps it once for both (`MaxGlassWallpaper.Key`).
  @MainActor func testC3NonKeyIsC2ByteForByte() throws {
    let input = try varied()
    for dark in [true, false] {
      let c3 = try XCTUnwrap(MaxGlassWallpaper.glaze(input, dark: dark, key: false, colour: .run4Spatial, space: space,
                                                         context: renderer))
      let c2 = try XCTUnwrap(MaxGlassWallpaper.glaze(input, dark: dark, key: false, colour: .run4, space: space,
                                                         context: renderer))
      XCTAssertEqual(try bytes(c3), try bytes(c2), "dark \(dark)")
      let c3Key = try XCTUnwrap(MaxGlassWallpaper.glaze(input, dark: dark, key: true, colour: .run4Spatial, space: space,
                                                         context: renderer))
      let c2Key = try XCTUnwrap(MaxGlassWallpaper.glaze(input, dark: dark, key: true, colour: .run4, space: space,
                                                         context: renderer))
      XCTAssertNotEqual(try bytes(c3Key), try bytes(c2Key), "dark \(dark): the key look takes the two blurs")
    }
    let base = MaxGlassWallpaper.Base(screen: 1, source: "test", file: nil, size: CGSize(width: 64, height: 40),
                                      scale: 2, space: "sRGB")
    func key(_ key: Bool, _ set: MaxGlassColour.Constants) -> MaxGlassWallpaper.Key {
      MaxGlassWallpaper.Key(base: base, dark: true, key: key, colour: set)
    }
    XCTAssertEqual(key(false, .run4Spatial), key(false, .run4))
    XCTAssertEqual(Set([key(false, .run4Spatial), key(false, .run4)]).count, 1)
    XCTAssertNotEqual(key(true, .run4Spatial), key(true, .run4))
    XCTAssertNotEqual(key(false, .run4Exact), key(false, .run4))
    XCTAssertEqual(key(false, .run4Spatial).otherLook, key(true, .run4Spatial))
  }

  /// Every cube has 9³ RGB values inside the encoding (−1…2): past it the GPU would clip what `flat` doesn't.
  func testTheCubesFitTheirSizeAndEncoding() {
    let n = MaxGlassSpatial.cubeSize, low = MaxGlassSpatial.cubeLow, high = low + MaxGlassSpatial.cubeSpan
    for dark in [true, false] {
      let look = picture(dark: dark)
      XCTAssertEqual(look.cubes.count, look.separate ? 2 : 1)
      XCTAssertEqual(look.sigmas.count, 2)
      for (cube, data) in zip(look.cubes, look.cubeData) {
        XCTAssertEqual(cube.count, n * n * n * 3, "dark \(dark)")
        XCTAssertEqual(data.count, n * n * n * 4 * MemoryLayout<Float>.size, "dark \(dark)")
        XCTAssertTrue(cube.allSatisfy { $0 >= low && $0 <= high }, "dark \(dark): \(cube.min()!)…\(cube.max()!)")
      }
    }
  }

  /// The app renderer's half-float steps (pinned for `c3`'s encoded cubes) draw `c3` and `c2` within 1 of 255 of a
  /// context with Core Image's default working format. A no-change check only: macOS's default is already half float,
  /// so this can't catch the pin being removed.
  func testTheAppRendererDrawsAsTheDefaultFormat() throws {
    let input = try varied()
    let plain = CIContext(options: [.workingColorSpace: space, .outputColorSpace: space, .cacheIntermediates: false])
    for set in [MaxGlassColour.Constants.run4Spatial, .run4] {
      for dark in [true, false] {
        for key in [true, false] {
          let shared = try bytes(XCTUnwrap(MaxGlassWallpaper.glaze(input, dark: dark, key: key, colour: set, space: space,
                                                                   context: renderer)))
          let other = try bytes(XCTUnwrap(MaxGlassWallpaper.glaze(input, dark: dark, key: key, colour: set, space: space,
                                                                  context: plain)))
          let most = zip(shared, other).map { abs(Int($0) - Int($1)) }.max() ?? 0
          XCTAssertLessThanOrEqual(most, 1, "\(set.rawValue) dark \(dark) key \(key)")
        }
      }
    }
  }
}
