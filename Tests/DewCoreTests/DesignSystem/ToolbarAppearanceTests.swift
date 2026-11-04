import XCTest
@testable import DewCore

/// The unified top bar's band over a page's measured top edge (`PageTopEdge.toolbarAppearance()`).
final class ToolbarAppearanceTests: XCTestCase {
  /// Slack's header in a screenshot (2026-10-08): 32 column means across the page's top 4 CSS px. It rises, then
  /// falls, then flattens.
  private let slack = ["732201", "752201", "762300", "782401", "7A2501", "772400", "752300", "742201", "722101", "702001",
                       "6E1F01", "6C1E01", "6A1D01", "681C02", "661B02", "631902", "611802", "5E1702", "5B1602", "571402",
                       "531203", "4F1003", "4A0D04", "450A04", "400705", "390405", "340205", "310104", "320105", "340205",
                       "360305", "370305"]

  private func edge(_ hexes: [String], deviation: Double = 1.0 / 255, start: Double = 0, end: Double = 1) -> PageTopEdge {
    PageTopEdge(columns: hexes.map { PageTopEdge.Column(mean: RGBA(hex: $0)!, deviation: deviation, withinTolerance: 1) },
                start: start, end: end)
  }

  /// A linear ramp from `a` to `b` in `n` columns.
  private func ramp(_ a: String, _ b: String, _ n: Int = 64) -> [RGBA] {
    let x = RGBA(hex: a)!, y = RGBA(hex: b)!
    return (0..<n).map { x.mixed(with: y, fraction: (Double($0) + 0.5) / Double(n)) }
  }

  private func edge(_ colors: [RGBA], leading: RGBA? = nil, trailing: RGBA? = nil) -> PageTopEdge {
    PageTopEdge(columns: colors.map { PageTopEdge.Column(mean: $0, deviation: 1.0 / 255) }, leading: leading, trailing: trailing)
  }

  /// Every measured column is within `tolerance` (ΔE76) of the band's colour at its centre.
  private func assertReconstructs(_ e: PageTopEdge, _ a: ToolbarAppearance, tolerance: Double = 2.0, file: StaticString = #filePath, line: UInt = #line) {
    for (i, c) in e.columns.enumerated() {
      let x = e.start + (e.end - e.start) * (Double(i) + 0.5) / Double(e.columns.count)
      let error = ColorMath.deltaE(c.mean.lab, a.color(at: x).lab)
      XCTAssertLessThanOrEqual(error, tolerance + 1e-9, "column \(i)", file: file, line: line)
    }
  }

  func testSlacksHeaderIsAGradientWithLightControls() throws {
    let e = edge(slack)
    let appearance = try XCTUnwrap(e.toolbarAppearance())
    guard case .gradient(let stops) = appearance else { return XCTFail("\(appearance)") }
    XCTAssertGreaterThanOrEqual(stops.count, 3, "the rise and the fall")
    XCTAssertLessThanOrEqual(stops.count, 8)
    XCTAssertEqual(stops.first?.location, 0)
    XCTAssertEqual(stops.last?.location, 1)
    XCTAssertEqual(stops.first?.color.hex, "732201", "the real left end")
    XCTAssertEqual(stops.last?.color.hex, "370305", "the real right end")
    XCTAssertFalse(appearance.prefersLightScheme, "light controls on the dark header")
    assertReconstructs(e, appearance)
  }

  func testFlatEdgeIsItsExactMeanNotAQuantisedBin() throws {
    // The engine's dominant bin reports CSS #ffcc00 as #FFCF03; the band takes the measured mean.
    let e = edge(Array(repeating: "FFCC00", count: 40))
    guard case .solid(let c)? = e.toolbarAppearance() else { return XCTFail("\(String(describing: e.toolbarAppearance()))") }
    XCTAssertEqual(c.hex, "FFCC00")
    // Dither of a unit either way is still one colour.
    let dithered = edge((0..<40).map { $0 % 2 == 0 ? "722100" : "732101" })
    guard case .solid? = dithered.toolbarAppearance() else { return XCTFail("\(String(describing: dithered.toolbarAppearance()))") }
  }

  func testMajorityFlatHeaderWithARampIsAGradient() throws {
    // 65 % one colour (the engine's dominant bin would call it uniform) and a ramp across the rest.
    let flat = Array(repeating: RGBA(hex: "1D2B53")!, count: 42)
    let e = edge(flat + ramp("1D2B53", "4A2553", 22))
    let appearance = try XCTUnwrap(e.toolbarAppearance())
    guard case .gradient = appearance else { return XCTFail("\(appearance)") }
    assertReconstructs(e, appearance)
  }

  func testSteepFullWidthRampStaysWithinFewStops() throws {
    let e = edge(ramp("1D4ED8", "0F172A"))
    let appearance = try XCTUnwrap(e.toolbarAppearance())
    guard case .gradient(let stops) = appearance else { return XCTFail("\(appearance)") }
    XCTAssertLessThanOrEqual(stops.count, 8)
    assertReconstructs(e, appearance)
  }

  func testHardSplitIsRejected() {
    let e = edge(Array(repeating: RGBA(hex: "3F0E40")!, count: 20) + Array(repeating: RGBA(hex: "FFFFFF")!, count: 44))
    XCTAssertNil(e.toolbarAppearance(), "a sidebar-coloured block beside white is two colours, not a ramp")
  }

  func testDetailAlongTheTopIsRejected() {
    var e = edge(Array(repeating: "202124", count: 40))
    e.columns[17].deviation = 40.0 / 255  // text or a logo touching the top
    XCTAssertNil(e.toolbarAppearance())
    var sparse = edge(Array(repeating: "202124", count: 40))
    sparse.columns[3].withinTolerance = 0.9  // a few stray pixels far off the column's colour
    XCTAssertNil(sparse.toolbarAppearance())
  }

  func testLineAlongTheTopIsRejected() {
    var e = edge(Array(repeating: "FFFFFF", count: 40))
    for i in e.columns.indices { e.columns[i].top = RGBA(hex: "F48024")! }  // a coloured rule over a white header
    XCTAssertNil(e.toolbarAppearance())
  }

  func testRampFromLightToDarkIsRejected() {
    XCTAssertNil(edge(ramp("FFFFFF", "000000")).toolbarAppearance(), "no one control appearance reads on both ends")
  }

  func testWavyEdgeNeedingTooManyStopsIsRejected() {
    let base = RGBA(hex: "3B5998")!
    let colors = (0..<64).map { i -> RGBA in
      let t = sin(Double(i) / 64 * 2 * .pi * 5) * 0.035
      return RGBA(r: base.r + t, g: base.g + t, b: base.b + t)
    }
    let e = edge(colors)
    XCTAssertNil(e.toolbarAppearance())
  }

  func testUnmeasurableEdgesAreRejected() {
    XCTAssertNil(edge(["202124"]).toolbarAppearance(), "one column")
    XCTAssertNil(PageTopEdge(columns: [], leading: nil, trailing: nil).toolbarAppearance())
  }

  func testScrollbarGutterCarriesTheNearestColourOver() throws {
    let e = edge(slack, end: 0.99)
    guard case .gradient(let stops)? = e.toolbarAppearance() else { return XCTFail() }
    XCTAssertLessThanOrEqual(stops.count, 8, "no extra stops for the gutter")
    XCTAssertEqual(try XCTUnwrap(stops.last).location, 0.99, accuracy: 1e-9)
    let appearance = ToolbarAppearance.gradient(stops)
    XCTAssertEqual(appearance.color(at: 1), stops.last?.color, "over the gutter: the page's last colour")
    let left = edge(slack, start: 0.01)
    guard case .gradient(let leftStops)? = left.toolbarAppearance() else { return XCTFail() }
    XCTAssertEqual(try XCTUnwrap(leftStops.first).location, 0.01, accuracy: 1e-9)
    XCTAssertEqual(ToolbarAppearance.gradient(leftStops).color(at: 0), leftStops.first?.color)
  }

  func testMeasurementsExactlyOnTheLimitsPass() {
    // Single-precision values from the engine, exactly on each limit.
    let colors = ramp("1D4ED8", "0F172A")
    let onLimits = PageTopEdge(columns: colors.map {
      PageTopEdge.Column(mean: $0, top: $0, bottom: RGBA(r: Double(Float($0.r + 3.0 / 255)), g: $0.g, b: $0.b),
                         deviation: Double(Float(3.0 / 255)), withinTolerance: Double(Float(0.95)))
    })
    XCTAssertNotNil(onLimits.toolbarAppearance())
    var over = onLimits
    over.columns[10].deviation = 3.2 / 255
    XCTAssertNil(over.toolbarAppearance())
  }

  func testPrecedenceMeasuredEdgeThenDominantThenThemeThenBackground() {
    let top = RGBA(hex: "202124")!, theme = RGBA(hex: "3B5998")!, background = RGBA(hex: "FFFFFF")!
    let colors = PageColors(sampledTop: top, themeColor: theme, background: background)
    XCTAssertEqual(colors.toolbarAppearance(edge: edge(slack)), edge(slack).toolbarAppearance())
    XCTAssertEqual(colors.toolbarAppearance(edge: nil), .solid(top))
    XCTAssertEqual(colors.toolbarAppearance(edge: edge(ramp("FFFFFF", "000000"))), .solid(top), "a rejected edge falls back")
    XCTAssertEqual(PageColors(themeColor: theme, background: background).toolbarAppearance(edge: nil), .solid(theme))
    XCTAssertEqual(PageColors(background: background).toolbarAppearance(edge: nil), .solid(background))
    XCTAssertNil(PageColors().toolbarAppearance(edge: nil))
  }

  func testGradientInterpolatesEncodedSRGB() {
    let a = ToolbarAppearance.gradient([.init(location: 0, color: RGBA(r: 0, g: 0, b: 0)), .init(location: 1, color: RGBA(r: 1, g: 0.5, b: 0))])
    XCTAssertEqual(a.color(at: 0.5).r, 0.5, accuracy: 1e-9)
    XCTAssertEqual(a.color(at: 0.5).g, 0.25, accuracy: 1e-9)
    XCTAssertEqual(a.color(at: -1), RGBA(r: 0, g: 0, b: 0))
    XCTAssertEqual(a.color(at: 2), RGBA(r: 1, g: 0.5, b: 0))
  }

  func testLabMatchesReferenceValues() {
    let white = RGBA(r: 1, g: 1, b: 1).lab
    XCTAssertEqual(white.l, 100, accuracy: 0.01)
    XCTAssertEqual(white.a, 0, accuracy: 0.01)
    XCTAssertEqual(white.b, 0, accuracy: 0.01)
    let red = RGBA(r: 1, g: 0, b: 0).lab  // CIELAB D65: 53.24, 80.09, 67.20
    XCTAssertEqual(red.l, 53.24, accuracy: 0.05)
    XCTAssertEqual(red.a, 80.09, accuracy: 0.05)
    XCTAssertEqual(red.b, 67.20, accuracy: 0.05)
  }

  func testClassificationIsCheap() {
    let e = edge(ramp("1D4ED8", "0F172A"))
    measure { for _ in 0..<100 { _ = e.toolbarAppearance() } }
  }
}
