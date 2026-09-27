import CoreGraphics
import XCTest
@testable import DewCore

final class KeyColorExtractionTests: XCTestCase {
  /// 300×300: top 30% saturated orange, rest white.
  private func makeImage() -> CGImage {
    let context = CGContext(data: nil, width: 300, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
    context.setFillColor(CGColor(srgbRed: 1, green: 0.4, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 210, width: 300, height: 90))
    return context.makeImage()!
  }

  func testWallpaperColoursFromKeyColours() throws {
    let colors = KeyColorExtraction.colors(of: makeImage())
    let accent = try XCTUnwrap(colors.accent)
    // Most colourful cluster (orange); adjusted to HSLuv S 100, L kept in 55...65 else 65.
    XCTAssertEqual(accent.hsluv.hue, RGBA(hex: "FF6600")!.hsluv.hue, accuracy: 15)
    XCTAssertEqual(accent.hsluv.saturation, 100, accuracy: 0.5)
    XCTAssertTrue((55...65.01).contains(accent.hsluv.lightness))
    // Average of 70% white + 30% orange, then quantised.
    let raw = try XCTUnwrap(KeyColorExtraction.averageColor(of: makeImage()))
    XCTAssertEqual(raw.r, 1, accuracy: 0.03)
    XCTAssertEqual(raw.g, 0.82, accuracy: 0.05)
    XCTAssertEqual(raw.b, 0.7, accuracy: 0.05)
    XCTAssertEqual(colors.average, raw.roundedToHPLuv())
    XCTAssertNotNil(colors.neutral)
    XCTAssertNotNil(colors.neutralDark)
  }

  /// The scoped software renderer (new-page wallpaper: no GPU caches outlive the call) gives the shared contexts' colours.
  func testScopedSoftwareRendererGivesTheSameColours() {
    let shared = KeyColorExtraction.colors(of: makeImage())
    let software = KeyColorExtraction.colors(of: makeImage(), renderer: .scopedSoftware)
    for (a, b) in [(shared.average, software.average), (shared.accent, software.accent), (shared.neutral, software.neutral),
                   (shared.neutralDark, software.neutralDark)] {
      guard let a, let b else { XCTAssertTrue(a == nil && b == nil); continue }
      XCTAssertEqual(a.r, b.r, accuracy: 1.5 / 255)
      XCTAssertEqual(a.g, b.g, accuracy: 1.5 / 255)
      XCTAssertEqual(a.b, b.b, accuracy: 1.5 / 255)
    }
  }
}
