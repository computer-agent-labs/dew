import AppKit
import XCTest
@testable import DewCore

final class TintBitmapTests: XCTestCase {
  /// `chart.bar.fill` drawn in `ink` the way the app tints a symbol (the template's coverage, then the ink over it), and
  /// a fully covered pixel of it read in `space`.
  private func symbolPixel(ink: NSColor, scale: CGFloat, readIn space: CGColorSpace) throws -> (image: CGImage, rgba: [UInt8]) {
    let symbol = try XCTUnwrap(NSImage(systemSymbolName: "chart.bar.fill", accessibilityDescription: nil)?
      .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .regular, scale: .medium)))
    symbol.isTemplate = true
    let size = symbol.size
    let ink = try XCTUnwrap(ink.usingColorSpace(.extendedSRGB))
    let whole = CGSize(width: (size.width * scale).rounded(.up), height: (size.height * scale).rounded(.up))
    let image = try XCTUnwrap(TintBitmap.image(pixelsWide: Int(whole.width), pixelsHigh: Int(whole.height),
                                               points: CGSize(width: whole.width / scale, height: whole.height / scale), inks: [ink]) {
      symbol.draw(in: CGRect(origin: .zero, size: size), from: .zero, operation: .sourceOver, fraction: 1)
      ink.set()
      CGRect(origin: .zero, size: size).fill(using: .sourceAtop)
    })
    let w = image.width, h = image.height
    var pixels = [UInt8](repeating: 0, count: w * h * 4)
    pixels.withUnsafeMutableBytes { buffer in
      let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      context?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    let covered = try XCTUnwrap(stride(from: 0, to: pixels.count, by: 4).first { pixels[$0 + 3] == 255 }, "no fully covered pixel")
    return (image, Array(pixels[covered..<covered + 4]))
  }

  func testMandarinSymbolKeepsItsDisplayP3Colour() throws {
    let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
    var mandarin = BrandColor.mandarin.nsColor
    Appearances.light.performAsCurrentDrawingAppearance { mandarin = BrandColor.mandarin.nsColor.usingColorSpace(.extendedSRGB)! }
    for scale in [1, 2] as [CGFloat] {
      // P3 #F75C00, as a mandarin fill beside it reads; an sRGB bitmap clipped it to #EC5A29.
      let (image, rgba) = try symbolPixel(ink: mandarin, scale: scale, readIn: p3)
      XCTAssertEqual(image.colorSpace?.name, CGColorSpace.displayP3)
      XCTAssertEqual(rgba.map(Int.init), [247, 92, 0, 255], "at \(scale)x")
    }
  }

  func testInksInsideSRGBStayInSRGB() throws {
    let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let cases: [(ink: NSColor, expected: [Int])] = [(NSColor(white: 0.5, alpha: 1), [128, 128, 128, 255]),
                                                    (NSColor(srgbRed: 0.2, green: 0.6, blue: 0.9, alpha: 1), [51, 153, 230, 255])]
    for (ink, expected) in cases {
      let (image, rgba) = try symbolPixel(ink: ink, scale: 2, readIn: srgb)
      XCTAssertEqual(image.colorSpace?.name, CGColorSpace.sRGB)
      XCTAssertEqual(rgba.map(Int.init), expected)
    }
  }

  /// A cap with a shadow at 2x, drawn as `Keycap` draws one: the same bytes as the device-RGB rep sized in points that
  /// glyphs were drawn into before, so the shadow's blur and offset stay in points (a context scaled with `scaleBy`
  /// left them in pixels, half as wide).
  func testShadowsStayInPointsAt2x() throws {
    let points = CGSize(width: 30, height: 20), wide = 60, high = 40
    let grey = try XCTUnwrap(NSColor(white: 0.4, alpha: 1).usingColorSpace(.extendedSRGB))
    func cap() {
      guard let cg = NSGraphicsContext.current?.cgContext else { return }
      cg.setShadow(offset: CGSize(width: 0, height: -1), blur: 4, color: CGColor(gray: 0, alpha: 0.5))
      grey.setFill()
      NSBezierPath(roundedRect: CGRect(x: 8, y: 6, width: 14, height: 8), xRadius: 2, yRadius: 2).fill()
    }
    let old = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: wide, pixelsHigh: high, bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                             bytesPerRow: 0, bitsPerPixel: 0))
    old.size = points
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: old)
    cap()
    NSGraphicsContext.restoreGraphicsState()
    let image = try XCTUnwrap(TintBitmap.image(pixelsWide: wide, pixelsHigh: high, points: points, inks: [grey], draw: cap))
    func bytes(_ image: CGImage) -> [UInt8] {
      var out = [UInt8](repeating: 0, count: wide * high * 4)
      out.withUnsafeMutableBytes { buffer in
        CGContext(data: buffer.baseAddress, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: wide * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
          .draw(image, in: CGRect(x: 0, y: 0, width: wide, height: high))
      }
      return out
    }
    let expected = bytes(try XCTUnwrap(old.cgImage)), drawn = bytes(image)
    let shaded = { (b: [UInt8]) in stride(from: 3, to: b.count, by: 4).filter { b[$0] > 0 }.count }
    XCTAssertEqual(shaded(drawn), shaded(expected), "the shadow covers as many pixels as before")
    XCTAssertEqual(drawn, expected)
  }
}
