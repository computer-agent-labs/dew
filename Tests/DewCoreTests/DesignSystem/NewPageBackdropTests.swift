import CoreGraphics
import XCTest
@testable import DewCore

final class NewPageBackdropTests: XCTestCase {
  private let box = CGSize(width: 1600, height: 1000)

  func testOneGradientPerDayInTurn() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    func day(_ d: Int) throws -> Date { try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 1, day: d, hour: 12))) }
    XCTAssertEqual(NewPageBackdrop.all.count, 7)
    XCTAssertEqual(NewPageBackdrop.pick(on: try day(1), calendar: calendar), NewPageBackdrop.all[0])
    XCTAssertEqual(NewPageBackdrop.pick(on: try day(2), calendar: calendar), NewPageBackdrop.all[1])
    XCTAssertEqual(NewPageBackdrop.pick(on: try day(7), calendar: calendar), NewPageBackdrop.all[6])
    XCTAssertEqual(NewPageBackdrop.pick(on: try day(8), calendar: calendar), NewPageBackdrop.all[0])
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

  func testColorsMixInSRGBAndCarryOnPastTheEnds() throws {
    let look = NewPageBackdrop.lavenderSky.light
    XCTAssertEqual(look.color(at: 0).hex, "CFC8FF")
    XCTAssertEqual(look.color(at: 1).hex, "DBE6FF")
    XCTAssertEqual(look.color(at: -0.3).hex, "CFC8FF")
    // Halfway in encoded sRGB, like CSS: (CF + DB) / 2 = D5, (C8 + E6) / 2 = D7.
    let mid = look.color(at: 0.5)
    XCTAssertEqual(mid.r * 255, (0xCF + 0xDB) / 2.0, accuracy: 1e-6)
    XCTAssertEqual(mid.g * 255, (0xC8 + 0xE6) / 2.0, accuracy: 1e-6)
    // The glow's paper from 70 % of the way out.
    XCTAssertEqual(NewPageBackdrop.sunriseGlow.light.color(at: 0.85).hex, "FFF2D8")
  }

  /// Light looks are light, so the top bar over them takes dark symbols; dark partners dark. A picture's average isn't
  /// rounded like a desktop picture's, which can take a loud light picture to a dark color.
  func testLightLooksAreLightAndDarkPartnersDark() {
    for backdrop in NewPageBackdrop.all {
      XCTAssertTrue(backdrop.light.prefersLightScheme, backdrop.name)
      XCTAssertFalse(backdrop.dark.prefersLightScheme, backdrop.name)
      XCTAssertTrue(backdrop.look(dark: true) == backdrop.dark && backdrop.look(dark: false) == backdrop.light)
    }
  }

  func testMagicTakesTheAverageAndKeepsTheBrandAccent() {
    let colors = NewPageBackdrop.Look(.linear(degrees: 180), [("D8E7F1", 0), ("DCE5D6", 1)]).wallpaperColors
    XCTAssertNil(colors.accent)
    XCTAssertNil(colors.neutral)
    let average = try? XCTUnwrap(colors.average)
    // Between the two stops (rounded to HPLuv).
    XCTAssertEqual(average?.b ?? 0, (Double(0xF1) + Double(0xD6)) / 2 / 255, accuracy: 0.03)
  }

  /// The carved mark's floor is the picture's tone with no dots in it: where the picture steps from shade to shade dot by
  /// dot, the soft color barely moves.
  func testTheSoftColorHasNoDots() throws {
    func step(_ a: RGBA, _ b: RGBA) -> Double { max(abs(a.r - b.r), abs(a.g - b.g), abs(a.b - b.b)) * 255 }
    // Over a 1120 × 740 box a dot is 2 pt.
    let box = CGSize(width: 1120, height: 740)
    var dotted = 0
    for backdrop in NewPageBackdrop.all {
      for look in [backdrop.light, backdrop.dark] {
        let picture = try XCTUnwrap(look.picture, backdrop.name)
        var dots = 0.0, soft = 0.0
        for y in stride(from: 201.0, to: 261, by: 2) {
          for x in stride(from: 531.0, to: 591, by: 2) {
            let here = CGPoint(x: x, y: y), next = CGPoint(x: x + 2, y: y)
            dots = max(dots, step(picture.color(at: here, in: box), picture.color(at: next, in: box)))
            soft = max(soft, step(picture.softColor(at: here, in: box), picture.softColor(at: next, in: box)))
          }
        }
        // The picture's own light and shade still moves it, a little at a time.
        XCTAssertLessThan(soft, 3, look.art ?? "")
        if dots > 8 {
          dotted += 1
          XCTAssertLessThan(soft, dots / 5, look.art ?? "")
        }
      }
    }
    XCTAssertGreaterThan(dotted, 10, "most of the pictures have dots there")
  }

  /// Every daily background draws its dithered picture, Light and Dark: the pictures ship in DewCore, and the colors
  /// the top bar and Magic read are the picture's.
  func testEveryBackgroundDrawsItsShippedPicture() throws {
    let looks = NewPageBackdrop.all.flatMap { [("\($0.name) light", $0.light), ("\($0.name) dark", $0.dark)] }
    XCTAssertEqual(looks.count, 14)
    for (name, look) in looks {
      let picture = try XCTUnwrap(look.picture, "\(name): \(look.art ?? "no picture")")
      XCTAssertEqual(look.average, picture.average, name)
      let corner = CGPoint(x: 2, y: 2)
      XCTAssertEqual(look.color(at: corner, in: box), picture.color(at: corner, in: box), name)
    }
    // The top bar is inked against the picture's dots under it, not its gradient's top edge.
    let clouds = NewPageBackdrop.Look(.linear(degrees: 160), [("808080", 0), ("808080", 1)], art: "backdrop-D1-clouds-dark")
    XCTAssertEqual(clouds.topBand.count, 5 * 3 * 17)
    // The clouds under its controls: the faded ink doesn't read there, so the controls take full ink.
    XCTAssertTrue(ToolbarInk(backgrounds: clouds.topBand, isDark: !clouds.prefersLightScheme).strong)
    // The daily pictures are quiet all over: no dot is far from the page's average.
    for (name, look) in looks {
      for y in stride(from: 5.0, to: 1000, by: 45) {
        for x in stride(from: 5.0, to: 1600, by: 45) {
          let dot = look.color(at: CGPoint(x: x, y: y), in: box)
          let off = max(abs(dot.r - look.average.r), abs(dot.g - look.average.g), abs(dot.b - look.average.b)) * 255
          XCTAssertLessThan(off, 64, "\(name) at \(x), \(y)")
        }
      }
    }
    XCTAssertEqual(NewPageBackdrop.Look(.linear(degrees: 180), [("000000", 0), ("FFFFFF", 1)]).topBand.map(\.hex), Array(repeating: "000000", count: 9))
  }
}
