import XCTest
@testable import DewCore

/// When a page card's toolbar band crossfades to a new colour (`ToolbarBandFade`): only past a just-noticeable distance.
final class ToolbarBandFadeTests: XCTestCase {
  private func rgba(_ hex: String) -> RGBA { RGBA(hex: hex)! }

  func testThresholdIsTheBandsOwnNoVisibleDifference() {
    // The band already draws an edge whose points are all within ΔE76 2 as one flat colour.
    XCTAssertEqual(ToolbarBandFade.fadeDistance, PageTopEdge.Limits.reconstruction)
    XCTAssertEqual(ToolbarBandFade.fadeDistance, 2.0)
    XCTAssertLessThan(ToolbarBandFade.skipDistance, ToolbarBandFade.fadeDistance)
  }

  func testDistanceIsCIE76OnTheSRGBColours() {
    XCTAssertEqual(ToolbarBandFade.distance([rgba("FFCC00")], [rgba("FFCC00")]), 0, accuracy: 1e-12)
    // Two 8-bit steps of green on #ffcc00: about 1.19.
    XCTAssertEqual(ToolbarBandFade.distance([rgba("FFCC00")], [rgba("FFCA00")]), 1.188, accuracy: 0.01)
    // Black to white: L* 0 to 100.
    XCTAssertEqual(ToolbarBandFade.distance([rgba("000000")], [rgba("FFFFFF")]), 100, accuracy: 0.01)
    // Symmetric.
    XCTAssertEqual(ToolbarBandFade.distance([rgba("336699")], [rgba("FFCC00")]),
                   ToolbarBandFade.distance([rgba("FFCC00")], [rgba("336699")]), accuracy: 1e-12)
  }

  func testOneEightBitStepOfAnyGreyIsNotSkipped() {
    // The skip is for jitter in the measured means, under one 8-bit step: a page changing its colour by one step is drawn.
    for v in stride(from: 0, through: 254, by: 1) {
      let a = RGBA(r: Double(v) / 255, g: Double(v) / 255, b: Double(v) / 255)
      let b = RGBA(r: Double(v + 1) / 255, g: Double(v + 1) / 255, b: Double(v + 1) / 255)
      XCTAssertGreaterThanOrEqual(ToolbarBandFade.distance([a], [b]), ToolbarBandFade.skipDistance, "grey \(v)")
    }
  }

  func testSteps() {
    XCTAssertEqual(ToolbarBandFade.step(distance: 0), .skip)
    XCTAssertEqual(ToolbarBandFade.step(distance: 0.2), .skip)
    XCTAssertEqual(ToolbarBandFade.step(distance: 0.25), .snap)
    XCTAssertEqual(ToolbarBandFade.step(distance: 1.19), .snap)
    XCTAssertEqual(ToolbarBandFade.step(distance: 2.0), .snap)
    XCTAssertEqual(ToolbarBandFade.step(distance: 2.01), .fade)
    XCTAssertEqual(ToolbarBandFade.step(distance: 35), .fade)
    XCTAssertEqual(ToolbarBandFade.step(distance: .infinity), .fade)
    // The kill switch: every change fades.
    XCTAssertEqual(ToolbarBandFade.step(distance: 0, everySample: true), .fade)
    XCTAssertEqual(ToolbarBandFade.step(distance: 1.19, everySample: true), .fade)
  }

  func testTheE2EFixturesStepsAreSmallAndItsLastStepIsBig() {
    // `UIBandFadeTests`: #ffcc00 down two green steps at a time, then #ffe680.
    let small = ["FFCC00", "FFCA00", "FFC800", "FFC600", "FFC400", "FFC200"].map(rgba)
    for (a, b) in zip(small, small.dropFirst()) {
      XCTAssertEqual(ToolbarBandFade.step(distance: ToolbarBandFade.distance([a], [b])), .snap, "\(a) → \(b)")
    }
    XCTAssertEqual(ToolbarBandFade.step(distance: ToolbarBandFade.distance([small.last!], [rgba("FFE680")])), .fade)
  }

  func testGradientsAreComparedAcrossTheBand() {
    let ramp = ToolbarAppearance.gradient([.init(location: 0, color: rgba("732201")), .init(location: 1, color: rgba("370305"))])
    let samples = ToolbarBandFade.samples(ramp)
    XCTAssertEqual(samples.count, ToolbarBandFade.samplePoints)
    XCTAssertEqual(ToolbarBandFade.distance([samples.first!], [rgba("732201")]), 0, accuracy: 1e-9)
    XCTAssertEqual(ToolbarBandFade.distance([samples.last!], [rgba("370305")]), 0, accuracy: 1e-9)
    XCTAssertEqual(ToolbarBandFade.distance(samples, samples), 0, accuracy: 1e-12)
    // Only the middle of the ramp changes: still seen.
    let kinked = ToolbarAppearance.gradient([.init(location: 0, color: rgba("732201")), .init(location: 0.5, color: rgba("A04010")),
                                             .init(location: 1, color: rgba("370305"))])
    XCTAssertEqual(ToolbarBandFade.step(distance: ToolbarBandFade.distance(samples, ToolbarBandFade.samples(kinked))), .fade)
    // A flat band against a ramp: every point against the one colour.
    let flat = ToolbarBandFade.samples(.solid(rgba("732201")))
    XCTAssertEqual(ToolbarBandFade.distance([rgba("732201")], samples), ToolbarBandFade.distance(flat, samples), accuracy: 1e-12)
    XCTAssertGreaterThan(ToolbarBandFade.distance([rgba("732201")], samples), ToolbarBandFade.fadeDistance)
  }

  func testGradientsAreComparedWhereTheBandIsDrawnNotAt9Points() {
    // Two dark ramps: within ΔE76 2 at 9 even points, 2.43 apart at 30/32, a point the band is drawn from.
    let a = ToolbarAppearance.gradient([.init(location: 0, color: rgba("5216F3")), .init(location: 1, color: rgba("270D0C"))])
    let b = ToolbarAppearance.gradient([.init(location: 0, color: rgba("5619F2")), .init(location: 1, color: rgba("260E10"))])
    let nine = { (g: ToolbarAppearance) in (0..<9).map { g.color(at: Double($0) / 8) } }
    XCTAssertLessThanOrEqual(ToolbarBandFade.distance(nine(a), nine(b)), ToolbarBandFade.fadeDistance)
    XCTAssertEqual(ToolbarBandFade.distance(a, b), 2.43, accuracy: 0.01)
    XCTAssertEqual(ToolbarBandFade.step(distance: ToolbarBandFade.distance(a, b)), .fade)
  }

  func testAGradientsChangeAtAStopBetweenTheDrawnPointsIsSeen() {
    // A stop at a column's centre (5/128 with 64 columns) is between two drawn points (1/32 and 2/32): only it changes.
    let a = rgba("202020"), b = rgba("E0E0E0")
    let ramp = ToolbarAppearance.gradient([.init(location: 0, color: a), .init(location: 1, color: b)])
    func on(_ x: Double) -> ToolbarAppearance.Stop { .init(location: x, color: a.mixed(with: b, fraction: x)) }
    var bump = on(5.0 / 128)
    bump.color = RGBA(r: bump.color.r + 16.0 / 255, g: bump.color.g + 16.0 / 255, b: bump.color.b + 16.0 / 255)
    let bumped = ToolbarAppearance.gradient([on(0), on(9.0 / 256), bump, on(11.0 / 256), on(1)])
    // The drawn points alone see no change; the stop does.
    XCTAssertEqual(ToolbarBandFade.distance(ToolbarBandFade.samples(ramp), ToolbarBandFade.samples(bumped)), 0, accuracy: 1e-9)
    XCTAssertTrue(ToolbarBandFade.locations(ramp, bumped).contains(5.0 / 128))
    XCTAssertEqual(ToolbarBandFade.step(distance: ToolbarBandFade.distance(ramp, bumped)), .fade)
    XCTAssertEqual(ToolbarBandFade.distance(ramp, ramp), 0, accuracy: 1e-12)
    // A flat band against a ramp: the same as its colour against every point.
    XCTAssertEqual(ToolbarBandFade.distance(.solid(a), ramp), ToolbarBandFade.distance([a], ToolbarBandFade.samples(ramp)),
                   accuracy: 1e-12)
  }

  func testNothingOrSeeThroughIsNeverASmallChange() {
    // New Page's band is clear: a change to or from it is never taken for a small one.
    XCTAssertEqual(ToolbarBandFade.distance([], [rgba("FFFFFF")]), .infinity)
    XCTAssertEqual(ToolbarBandFade.distance([RGBA(r: 1, g: 1, b: 1, a: 0)], [rgba("FFFFFF")]), .infinity)
    XCTAssertEqual(ToolbarBandFade.distance([rgba("FFFFFF"), rgba("FFFFFF")], [rgba("FFFFFF"), rgba("FFFFFF"), rgba("FFFFFF")]),
                   .infinity)
  }
}
