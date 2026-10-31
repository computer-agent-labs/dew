import CoreGraphics
import XCTest
@testable import DewCore

final class NewPageBackdropTests: XCTestCase {
  private let box = CGSize(width: 1600, height: 1000)

  func testOneGradientPerDayInTurn() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    func day(_ d: Int) throws -> Date { try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 1, day: d, hour: 12))) }
    XCTAssertEqual(NewPageBackdrop.all.count, 4)
    XCTAssertEqual(NewPageBackdrop.pick(on: try day(1), calendar: calendar), NewPageBackdrop.all[0])
    XCTAssertEqual(NewPageBackdrop.pick(on: try day(2), calendar: calendar), NewPageBackdrop.all[1])
    XCTAssertEqual(NewPageBackdrop.pick(on: try day(4), calendar: calendar), NewPageBackdrop.all[3])
    XCTAssertEqual(NewPageBackdrop.pick(on: try day(5), calendar: calendar), NewPageBackdrop.all[0])
  }

  func testLinearPositionsFollowTheCSSGradientLine() {
    let down = NewPageBackdrop.Look(.linear(degrees: 180), [("000000", 0), ("FFFFFF", 1)])
    XCTAssertEqual(down.position(of: CGPoint(x: 300, y: 0), in: box), 0, accuracy: 1e-9)
    XCTAssertEqual(down.position(of: CGPoint(x: 300, y: 1000), in: box), 1, accuracy: 1e-9)
    XCTAssertEqual(down.position(of: CGPoint(x: 0, y: 500), in: box), 0.5, accuracy: 1e-9)
    let right = NewPageBackdrop.Look(.linear(degrees: 90), [("000000", 0), ("FFFFFF", 1)])
    XCTAssertEqual(right.position(of: CGPoint(x: 0, y: 10), in: box), 0, accuracy: 1e-9)
    XCTAssertEqual(right.position(of: CGPoint(x: 1600, y: 10), in: box), 1, accuracy: 1e-9)
    // An angled line runs corner to corner: the CSS line's ends are where the corners' perpendiculars meet it.
    let angled = NewPageBackdrop.Look(.linear(degrees: 160), [("000000", 0), ("FFFFFF", 1)])
    XCTAssertEqual(angled.position(of: .zero, in: box), 0, accuracy: 1e-9)
    XCTAssertEqual(angled.position(of: CGPoint(x: 1600, y: 1000), in: box), 1, accuracy: 1e-9)
  }

  func testRadialPositionsAreFractionsOfTheEllipse() {
    let glow = NewPageBackdrop.sunriseGlow.light
    XCTAssertEqual(glow.position(of: CGPoint(x: 800, y: 1100), in: box), 0, accuracy: 1e-9)
    // 120 % of the width across, 90 % of the height up.
    XCTAssertEqual(glow.position(of: CGPoint(x: 800 + 1920, y: 1100), in: box), 1, accuracy: 1e-9)
    XCTAssertEqual(glow.position(of: CGPoint(x: 800, y: 1100 - 900), in: box), 1, accuracy: 1e-9)
  }

  func testColoursMixInSRGBAndCarryOnPastTheEnds() throws {
    let look = NewPageBackdrop.lavenderSky.light
    XCTAssertEqual(look.color(at: 0).hex, "E5DEF8")
    XCTAssertEqual(look.color(at: 1).hex, "D8E7F1")
    XCTAssertEqual(look.color(at: -0.3).hex, "E5DEF8")
    // Halfway in encoded sRGB, like CSS: (E5 + D8) / 2 = DE.8, (DE + E7) / 2 = E2.8, (F8 + F1) / 2 = F4.8.
    let mid = look.color(at: 0.5)
    XCTAssertEqual(mid.r * 255, (0xE5 + 0xD8) / 2.0, accuracy: 1e-6)
    XCTAssertEqual(mid.g * 255, (0xDE + 0xE7) / 2.0, accuracy: 1e-6)
    // The glow's cream from 70 % of the way out.
    XCTAssertEqual(NewPageBackdrop.sunriseGlow.light.color(at: 0.85).hex, "FFF8EB")
  }

  func testLightLooksAreLightAndDarkPartnersDark() {
    for backdrop in NewPageBackdrop.all {
      XCTAssertTrue(backdrop.light.prefersLightScheme, backdrop.name)
      XCTAssertFalse(backdrop.dark.prefersLightScheme, backdrop.name)
      XCTAssertTrue(backdrop.look(dark: true) == backdrop.dark && backdrop.look(dark: false) == backdrop.light)
    }
  }

  func testMagicTakesTheAverageAndKeepsTheBrandAccent() {
    let colors = NewPageBackdrop.skySage.light.wallpaperColors
    XCTAssertNil(colors.accent)
    XCTAssertNil(colors.neutral)
    let average = try? XCTUnwrap(colors.average)
    // Between the two stops (rounded to HPLuv).
    XCTAssertEqual(average?.b ?? 0, (Double(0xF1) + Double(0xD6)) / 2 / 255, accuracy: 0.03)
  }
}
