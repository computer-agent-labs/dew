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

  // MARK: The shared contexts are let go once idle

  /// A pair of contexts that counts how often it is made; let go `after` seconds without a call.
  /// The releases the contexts asked for, run when the test says (any thread may ask).
  private final class Releases: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [(delay: TimeInterval, release: @Sendable () -> Void)] = []
    var delays: [TimeInterval] { lock.withLock { waiting.map(\.delay) } }
    func add(_ delay: TimeInterval, _ release: @escaping @Sendable () -> Void) { lock.withLock { waiting.append((delay, release)) } }
    /// Runs the oldest release asked for (its idle time is up).
    func runNext() { lock.withLock { waiting.removeFirst() }.release() }
    func runAll() { while !delays.isEmpty { runNext() } }
  }

  private func counting(after: TimeInterval?, _ releases: Releases) -> KeyColorExtraction.SharedContexts {
    KeyColorExtraction.SharedContexts(releaseAfter: after, releaseLater: { releases.add($0, $1) }) {
      (CIContext(options: [.useSoftwareRenderer: true]), CIContext(options: [.useSoftwareRenderer: true]))
    }
  }

  func testTheContextsAreMadeOnceForABurstAndLetGoWhenIdle() {
    let releases = Releases()
    let contexts = counting(after: 0.2, releases)
    XCTAssertFalse(contexts.isHeld)
    for _ in 0..<5 { contexts.use { _, _ in () } }
    XCTAssertEqual(contexts.made, 1, "a burst shares one pair")
    XCTAssertTrue(contexts.isHeld)
    XCTAssertEqual(releases.delays, Array(repeating: 0.2, count: 5), "each call's end asks for a release after the idle time")
    releases.runAll()
    XCTAssertFalse(contexts.isHeld, "let go once idle")
    contexts.use { _, _ in () }
    XCTAssertEqual(contexts.made, 2, "made again on the next call")
  }

  func testACallInsideTheIdleTimeKeepsThem() {
    let releases = Releases()
    let contexts = counting(after: 1, releases)
    contexts.use { _, _ in () }   // its release comes 1 s on
    contexts.use { _, _ in () }   // within that second: this one's release comes 1 s after it
    releases.runNext()
    XCTAssertTrue(contexts.isHeld, "the first call's release passed and must not have taken them")
    XCTAssertEqual(contexts.made, 1)
    releases.runNext()
    XCTAssertFalse(contexts.isHeld, "the last call's release takes them")
  }

  func testAContextInUseIsNeverLetGo() {
    let releases = Releases()
    let contexts = counting(after: 0.05, releases)
    contexts.use { _, _ in
      contexts.letGoIfIdle()          // a release while the call runs
      XCTAssertTrue(contexts.isHeld, "held while a call runs")
    }
    releases.runAll()
    XCTAssertFalse(contexts.isHeld, "let go once that call ended")
    XCTAssertEqual(contexts.made, 1)
  }

  func testCallsFromManyThreadsShareThePair() {
    let releases = Releases()
    let contexts = counting(after: 5, releases)
    DispatchQueue.concurrentPerform(iterations: 64) { _ in contexts.use { _, _ in Thread.sleep(forTimeInterval: 0.001) } }
    XCTAssertEqual(contexts.made, 1)
    XCTAssertTrue(contexts.isHeld)
  }

  /// The kill switch's arm (`DEW_KEYCOLOR_CONTEXTS_ALWAYS=1`): no release time, the pair stays.
  func testWithoutAReleaseTimeThePairStays() {
    let releases = Releases()
    let contexts = counting(after: nil, releases)
    contexts.use { _, _ in () }
    XCTAssertEqual(releases.delays, [], "no release asked for")
    XCTAssertTrue(contexts.isHeld)
    XCTAssertEqual(contexts.made, 1)
  }

  /// Small favicons (≤ 200 px) skip upscaling and still return accurate cluster and accent colours from the single render.
  func testSmallFaviconExtractsKeyColoursWithoutUpscaling() throws {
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
    XCTAssertNotNil(colors.average)
  }

  /// Colours from a pair made again are the same as from the first.
  func testColoursAreTheSameAfterTheContextsWereMadeAgain() {
    let first = KeyColorExtraction.colors(of: makeImage())
    let made = KeyColorExtraction.shared.made
    KeyColorExtraction.shared.letGoIfIdle()
    let second = KeyColorExtraction.colors(of: makeImage())
    XCTAssertGreaterThan(KeyColorExtraction.shared.made, made, "made again")
    XCTAssertEqual(first.average, second.average)
    XCTAssertEqual(first.accent, second.accent)
    XCTAssertEqual(first.neutral, second.neutral)
    XCTAssertEqual(first.neutralDark, second.neutralDark)
  }
}
