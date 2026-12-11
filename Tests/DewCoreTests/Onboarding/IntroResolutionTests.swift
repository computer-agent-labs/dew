import XCTest
@testable import DewCore

final class IntroResolutionTests: XCTestCase {
  private static let oneX = 1600.0 * 1000, thirteen = 2880.0 * 1800, retina = 3200.0 * 2000
  private static let fiveK = 5120.0 * 2880, sixK = 6016.0 * 3384

  /// The scale the intros' glass is drawn at, at 60 Hz, from its full-size probe frame (`probeScale = 1`).
  /// Rows cover full-size probes on an Intel UHD 630 with the multi-pass renderer, slower GPUs, and 5K/6K displays.
  func testScaleFromAProbeFrame() {
    let rows: [(probe: Double, screen: Double, scale: Double, note: String)] = [
      (2.17, Self.oneX, 1, "1x first launch, UHD 630: full size"),
      (3.62, Self.oneX, 1, "1x sign-in, UHD 630: full size"),
      (6.50, Self.thirteen, 1, "13\" Retina first launch, UHD 630: full size"),
      (8.09, Self.thirteen, 1, "13\" Retina sign-in card, UHD 630: full size"),
      (8.13, Self.thirteen, 1, "13\" Retina sign-in large pane, UHD 630: full size"),
      (12.0, Self.thirteen, 0.85, "13\" Retina, slower GPU scales down"),
      (7.78, Self.retina, 1, "1600×1000 pt Retina first launch, UHD 630: full size"),
      (8.68, Self.retina, 0.95, "1600×1000 pt Retina sign-in card, UHD 630: slight scale"),
      (9.90, Self.retina, 0.9, "1600×1000 pt Retina sign-in large pane, UHD 630: slight scale"),
      (100, Self.thirteen, 0.35, "far too slow: never under the floor"),
      // 5K and 6K: WindowServer's allowance (1 ms a million pixels) would take the whole frame there; capped at half
      // the playable share, a GPU fast enough still draws at or near full size.
      (6.0, Self.fiveK, 1, "5K, a GPU that keeps up: full size"),
      (8.0, Self.fiveK, 0.95, "5K, a GPU just short of it"),
      (20.0, Self.fiveK, 0.6, "5K, a mid-range GPU"),
      (22.0, Self.fiveK, 0.55, "5K, a UHD 630"),
      (100.0, Self.fiveK, 0.35, "5K, far too slow: the floor"),
      (6.0, Self.sixK, 1, "6K, a GPU that keeps up: full size"),
      (16.0, Self.sixK, 0.65, "6K, a mid-range GPU"),
    ]
    for row in rows {
      XCTAssertEqual(IntroResolution.scale(probeMs: row.probe, probeScale: 1, frameInterval: 1.0 / 60, screenPixels: row.screen),
                     row.scale, accuracy: 1e-9, row.note)
    }
  }

  /// Above the floor, what it draws plus putting it on screen fits the playable share of a frame.
  func testWhatItDrawsFitsTheFrame() {
    for screen in [Self.oneX, Self.thirteen, Self.retina, Self.fiveK, Self.sixK] {
      let budget = 1000.0 / 60 * IntroResolution.playableShare
        - IntroResolution.compositeMs(frameInterval: 1.0 / 60, screenPixels: screen)
      XCTAssertGreaterThan(budget, 0, "something is left for the glass at \(screen) pixels")
      for probe in stride(from: 2.0, through: 80.0, by: 1.0) {
        let s = IntroResolution.scale(probeMs: probe, probeScale: 1, frameInterval: 1.0 / 60, screenPixels: screen)
        if s > IntroResolution.minimumScale { XCTAssertLessThanOrEqual(probe * s * s, budget + 1e-9, "\(probe) ms at \(s)") }
      }
    }
  }

  func testNoMeasurementKeepsFullSize() {
    XCTAssertEqual(IntroResolution.scale(probeMs: 0, probeScale: 1, frameInterval: 1.0 / 60, screenPixels: Self.thirteen), 1)
    XCTAssertEqual(IntroResolution.scale(probeMs: 30, probeScale: 0, frameInterval: 1.0 / 60, screenPixels: Self.thirteen), 1)
  }
}
