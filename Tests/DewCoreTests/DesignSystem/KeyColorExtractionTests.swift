import CoreGraphics
import CoreImage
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

  func testWallpaperColorsFromKeyColors() throws {
    let colors = KeyColorExtraction.colors(of: makeImage())
    let accent = try XCTUnwrap(colors.accent)
    // Most colorful cluster (orange); adjusted to HSLuv S 100, L kept in 55...65 else 65.
    XCTAssertEqual(accent.hsluv.hue, RGBA(hex: "FF6600")!.hsluv.hue, accuracy: 15)
    XCTAssertEqual(accent.hsluv.saturation, 100, accuracy: 0.5)
    XCTAssertTrue((55...65.01).contains(accent.hsluv.lightness))
    XCTAssertNotNil(colors.neutral)
    XCTAssertNotNil(colors.neutralDark)
  }

  /// The scoped software renderer (no GPU caches outlive the call) gives the shared context's colors.
  func testScopedSoftwareRendererGivesTheSameColors() {
    let shared = KeyColorExtraction.colors(of: makeImage())
    let software = KeyColorExtraction.colors(of: makeImage(), renderer: .scopedSoftware)
    for (a, b) in [(shared.accent, software.accent), (shared.neutral, software.neutral),
                   (shared.neutralDark, software.neutralDark)] {
      guard let a, let b else { XCTAssertTrue(a == nil && b == nil); continue }
      XCTAssertEqual(a.r, b.r, accuracy: 1.5 / 255)
      XCTAssertEqual(a.g, b.g, accuracy: 1.5 / 255)
      XCTAssertEqual(a.b, b.b, accuracy: 1.5 / 255)
    }
  }

  // MARK: The shared context is kept

  /// A software context that counts how often it is made.
  private func counting() -> KeyColorExtraction.SharedContexts {
    KeyColorExtraction.SharedContexts { CIContext(options: [.useSoftwareRenderer: true]) }
  }

  func testTheContextIsMadeOnceAndKept() {
    let contexts = counting()
    XCTAssertFalse(contexts.isHeld)
    for _ in 0..<5 { contexts.use { _ in () } }
    XCTAssertEqual(contexts.made, 1, "calls share one context")
    XCTAssertTrue(contexts.isHeld)
  }

  func testCallsFromManyThreadsShareTheContext() {
    let contexts = counting()
    DispatchQueue.concurrentPerform(iterations: 64) { _ in contexts.use { _ in Thread.sleep(forTimeInterval: 0.001) } }
    XCTAssertEqual(contexts.made, 1)
    XCTAssertTrue(contexts.isHeld)
  }

  /// Critical memory pressure lets the context go, but never under a call; the next call makes it again.
  func testAPressureReleaseWaitsForCallsAndTheNextCallMakesItAgain() {
    let contexts = counting()
    contexts.use { _ in
      contexts.release()
      XCTAssertTrue(contexts.isHeld, "held while a call runs")
    }
    contexts.release()
    XCTAssertFalse(contexts.isHeld)
    contexts.use { _ in () }
    XCTAssertEqual(contexts.made, 2, "made again on the next call")
  }

  /// Small favicons (≤ 200 px) skip upscaling and still return accurate cluster and accent colors from the single render.
  func testSmallFaviconExtractsKeyColorsWithoutUpscaling() throws {
    let context = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
    context.setFillColor(CGColor(srgbRed: 0, green: 0.45, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 10, width: 16, height: 6))
    let favicon = context.makeImage()!

    let clusters = try XCTUnwrap(KeyColorExtraction.keyColors(of: favicon, count: 4))
    XCTAssertEqual(clusters.count, 4)
    XCTAssertTrue(clusters.allSatisfy { $0.a == 1 })
    XCTAssertEqual(KeyColorExtraction.keyColors(of: favicon, count: 0), [])

    let colors = KeyColorExtraction.colors(of: favicon)
    let accent = try XCTUnwrap(colors.accent)
    XCTAssertEqual(accent.hsluv.hue, RGBA(hex: "0073FF")!.hsluv.hue, accuracy: 20)
  }

  /// Colors from a context made again are the same as from the first.
  func testColorsAreTheSameAfterTheContextWasMadeAgain() throws {
    let first = KeyColorExtraction.colors(of: makeImage())
    let made = KeyColorExtraction.shared.made
    KeyColorExtraction.releaseForMemoryPressure()
    let second = KeyColorExtraction.colors(of: makeImage())
    XCTAssertGreaterThan(KeyColorExtraction.shared.made, made, "made again")
    XCTAssertEqual(first.accent, second.accent)
    XCTAssertEqual(first.neutral, second.neutral)
    XCTAssertEqual(first.neutralDark, second.neutralDark)
  }
}
