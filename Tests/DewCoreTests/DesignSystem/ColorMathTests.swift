import AppKit
import XCTest
@testable import DewCore

final class ColorMathTests: XCTestCase {
  private let zeroLight = RGBA(hex: "FFFCFA")!
  private let zeroDark = RGBA(hex: "15171E")!

  // MARK: highlighted (golden table)

  func testHighlightedGoldenTableLight() {
    assertHex(zeroLight.highlighted(.low), "FFF2E8")
    assertHex(zeroLight.highlighted(.mild), "FFEBDC")
    assertHex(zeroLight.highlighted(.medium), "FFCB9C")
    assertHex(zeroLight.highlighted(.strong), "FFB55D")
  }

  func testHighlightedGoldenTableDark() {
    assertHex(zeroDark.highlighted(.low), "232630")
    assertHex(zeroDark.highlighted(.mild), "2D313D")
    assertHex(zeroDark.highlighted(.medium), "5E657A")
    assertHex(zeroDark.highlighted(.strong), "848AA3")
  }

  func testHighlightedLightnessRules() {
    // L < threshold → +2.5·amount; L < 50 → −amount; L ≤ 100 − threshold → +amount; else −amount.
    let veryDark = RGBA(hsluv: HSLuvColor(hue: 200, saturation: 50, lightness: 5))
    XCTAssertEqual(veryDark.highlighted(.low).hsluv.lightness, 12.5, accuracy: 0.01)
    let dark = RGBA(hsluv: HSLuvColor(hue: 200, saturation: 50, lightness: 30))
    XCTAssertEqual(dark.highlighted(.medium).hsluv.lightness, 16, accuracy: 0.01)
    let light = RGBA(hsluv: HSLuvColor(hue: 200, saturation: 50, lightness: 60))
    XCTAssertEqual(light.highlighted(.mild).hsluv.lightness, 65, accuracy: 0.01)
    let nearWhite = RGBA(hsluv: HSLuvColor(hue: 200, saturation: 50, lightness: 95))
    XCTAssertEqual(nearWhite.highlighted(.low).hsluv.lightness, 92, accuracy: 0.01)
    // Uncapped: threshold = amount, no 2.5x jump.
    XCTAssertEqual(veryDark.highlightedUncapped(.mild).hsluv.lightness, 0, accuracy: 0.01)
    XCTAssertEqual(veryDark.highlightedUncapped(.medium).hsluv.lightness, 19, accuracy: 0.01)
    XCTAssertEqual(zeroLight.highlighted(nil), zeroLight)
  }

  func testDynamicHighlightedResolvesPerAppearance() {
    let low = NSColor.staticBackground.highlighted(.low)
    assertHex(low.rgba(for: Appearances.light), "FFF2E8")
    assertHex(low.rgba(for: Appearances.dark), "232630")
    // Chained dynamic operations resolve in the same appearance.
    assertHex(NSColor.staticBackground.highlighted(.low).highlighted(.low).rgba(for: Appearances.dark), zeroDark.highlighted(.low).highlighted(.low).hex)
  }

  func testLightenInvertsInDarkMode() {
    let base = RGBA(hsluv: HSLuvColor(hue: 40, saturation: 60, lightness: 50))
    XCTAssertEqual(base.lighten(by: 10).hsluv.lightness, 60, accuracy: 0.01)
    XCTAssertEqual(base.lighten(by: 10, isDark: true).hsluv.lightness, 40, accuracy: 0.01)
    XCTAssertEqual(base.lighten(by: 10, isDark: true, invertInDarkMode: false).hsluv.lightness, 60, accuracy: 0.01)
    XCTAssertEqual(base.darken(by: 60).hsluv.lightness, 0, accuracy: 0.01)

    let dynamic = NSColor(themeRGBA: base).lighten(by: 10)
    XCTAssertEqual(dynamic.rgba(for: Appearances.light).hsluv.lightness, 60, accuracy: 0.05)
    XCTAssertEqual(dynamic.rgba(for: Appearances.dark).hsluv.lightness, 40, accuracy: 0.05)
  }

  func testHueAndSaturationOperations() {
    let base = RGBA(hex: "3B5998")!
    XCTAssertEqual(base.withHue(273.2).hsluv.hue, 273.2, accuracy: 0.01)
    XCTAssertEqual(base.withHue(273.2).hsluv.lightness, base.hsluv.lightness, accuracy: 0.01)
    XCTAssertEqual(base.withLightness(65).hsluv.lightness, 65, accuracy: 0.01)
    XCTAssertEqual(base.withSaturation(100).hsluv.saturation, 100, accuracy: 0.01)
    XCTAssertEqual(base.saturate(by: 200).hsluv.saturation, 100, accuracy: 0.01)
    XCTAssertEqual(base.rotateHue(by: 10).hsluv.hue, (base.hsluv.hue + 10).truncatingRemainder(dividingBy: 360), accuracy: 0.01)
    // matchHue keeps own pastel saturation and lightness, takes the other hue (HPLuv).
    let matched = zeroDark.matchHue(to: RGBA(r: 1, g: 150 / 255, b: 56 / 255))
    assertHex(matched, "1D1611")
    XCTAssertEqual(matched.hpluv.lightness, zeroDark.hpluv.lightness, accuracy: 0.01)
  }

  // MARK: roundedToHPLuv

  func testRoundedToHPLuvQuantisesDarkColours() {
    // FFCC99: a saturated light colour (HSLuv S > 70, L < 90) is forced dark too (old quirk).
    for hex in ["202124", "1A1A1A", "3B5998", "336699", "FF6600", "FF0000", "FFCC99"] {
      let rounded = RGBA(hex: hex)!.roundedToHPLuv()
      XCTAssertLessThanOrEqual(rounded.hsluv.lightness, 15.01, hex)
    }
    // Saturated mid colours are forced dark: red → L 15.
    XCTAssertEqual(RGBA(hex: "FF0000")!.roundedToHPLuv().hsluv.lightness, 15, accuracy: 0.01)
  }

  func testRoundedToHPLuvQuantisesLightColours() {
    for hex in ["808080", "E8F0FE", "F5F5F5", "AABBCC", "D0C8B0"] {
      let rounded = RGBA(hex: hex)!.roundedToHPLuv()
      XCTAssertGreaterThanOrEqual(rounded.hsluv.lightness, 84.99, hex)
    }
    // Mid grey (L 53.6) jumps to 85.
    XCTAssertEqual(RGBA(hex: "808080")!.roundedToHPLuv().hsluv.lightness, 85, accuracy: 0.01)
  }

  func testRoundedToHPLuvWhiteAndNearWhite() {
    XCTAssertEqual(RGBA(hex: "FFFFFF")!.roundedToHPLuv().hex, "FFFFFF")
    XCTAssertEqual(RGBA(hex: "000000")!.roundedToHPLuv().hex, "000000")
    // L > 98 keeps its HSLuv saturation.
    assertHex(zeroLight.roundedToHPLuv(), "FFFCFA", tolerance: 1)
    // Alpha is preserved.
    XCTAssertEqual(RGBA(r: 0.5, g: 0.5, b: 0.5, a: 0.4).roundedToHPLuv().a, 0.4)
  }

  // MARK: roundedToAccent

  func testRoundedToAccentRejectsGreys() {
    for hex in ["FFFFFF", "000000", "808080", "F5F5F5", "1A1A1A", "202124", "E8F0FE"] {
      XCTAssertNil(RGBA(hex: hex)!.roundedToAccent(), hex)
    }
    // Non-failable always produces an accent.
    XCTAssertNotNil(RGBA(hex: "808080")!.roundedToAccent(failable: false))
  }

  func testRoundedToAccentClampsLightness() {
    let dark = RGBA(hex: "3B5998")!.roundedToAccent()!
    XCTAssertEqual(dark.hsluv.lightness, 55, accuracy: 0.01)
    XCTAssertEqual(dark.hsluv.saturation, 100, accuracy: 0.01)
    XCTAssertEqual(dark.hsluv.hue, RGBA(hex: "3B5998")!.hsluv.hue, accuracy: 0.01)

    let inBand = RGBA(hex: "FF6600")!.roundedToAccent()!
    XCTAssertEqual(inBand.hsluv.lightness, RGBA(hex: "FF6600")!.hsluv.lightness, accuracy: 0.01)

    let light = RGBA(hsluv: HSLuvColor(hue: 140, saturation: 90, lightness: 82)).roundedToAccent(failable: false)!
    XCTAssertEqual(light.hsluv.lightness, 75, accuracy: 0.01)
  }

  func testColorfulTargetSaturationFollowsRaspberry() {
    // Raspberry's raw Display-P3 components read as sRGB, like the old launch-time assignment.
    XCTAssertEqual(ColorMath.colorfulTargetSaturation(systemIsDark: false), RGBA(r: 1, g: 0.3, b: 0.439).hpluv.pastelSaturation, accuracy: 1e-9)
    XCTAssertGreaterThan(ColorMath.colorfulTargetSaturation(systemIsDark: false), ColorMath.colorfulTargetSaturation(systemIsDark: true))
    XCTAssertEqual(ColorMath.colorfulScore(pastelSaturation: 3, lightness: 50), 0.4)
    XCTAssertEqual(ColorMath.colorfulScore(pastelSaturation: 100, lightness: 60, targetSaturation: 100), 1, accuracy: 1e-9)
  }

  // MARK: monochrome

  func testMonochromeDetectionAndMonoChromeSafe() {
    XCTAssertTrue(RGBA(hex: "808080")!.isBasicallyMonochrome)
    XCTAssertTrue(RGBA(hex: "FFFFFF")!.isBasicallyMonochrome)
    XCTAssertTrue(RGBA(hex: "050505")!.isBasicallyMonochrome)
    XCTAssertFalse(RGBA(hex: "3B5998")!.isBasicallyMonochrome)

    // White (L 100): dark mode ½(100 + 50) = 75, light mode 25.
    let white = RGBA(hex: "FFFFFF")!
    XCTAssertEqual(white.monoChromeSafe(isDark: true).hsluv.lightness, 75, accuracy: 0.01)
    XCTAssertEqual(white.monoChromeSafe(isDark: false).hsluv.lightness, 25, accuracy: 0.01)
    // Colourful colours pass through untouched.
    let blue = RGBA(hex: "3B5998")!
    XCTAssertEqual(blue.monoChromeSafe(isDark: true), blue)

    let dynamic = NSColor(themeRGBA: RGBA(hex: "000000")!).monoChromeSafe
    XCTAssertEqual(dynamic.rgba(for: Appearances.dark).hsluv.lightness, 75, accuracy: 0.05)
    XCTAssertEqual(dynamic.rgba(for: Appearances.light).hsluv.lightness, 25, accuracy: 0.05)
  }

  func testPrefersLightScheme() {
    XCTAssertTrue(zeroLight.prefersLightScheme)
    XCTAssertFalse(zeroDark.prefersLightScheme)
    XCTAssertTrue(RGBA(hsluv: HSLuvColor(hue: 0, saturation: 0, lightness: 49.6)).prefersLightScheme)
    XCTAssertFalse(RGBA(hsluv: HSLuvColor(hue: 0, saturation: 0, lightness: 49.4)).prefersLightScheme)
    XCTAssertEqual(NSColor.staticBackground.preferredColorScheme(for: Appearances.dark), .dark)
  }

  // MARK: hex

  func testHexParsing() {
    assertHex(RGBA(hex: "#FFFCFA"), "FFFCFA", tolerance: 0)
    assertHex(RGBA(hex: "f60"), "FF6600", tolerance: 0)
    let argb = RGBA(hex: "80FF0000")!
    XCTAssertEqual(argb.a, 128 / 255, accuracy: 1e-9)
    XCTAssertEqual(argb.r, 1)
    XCTAssertEqual(argb.g, 0)
    XCTAssertNil(RGBA(hex: "12345"))
    XCTAssertNil(RGBA(hex: "GGGGGG"))
    XCTAssertNil(RGBA(hex: ""))
  }

  func testHexFormatting() {
    XCTAssertEqual(RGBA(r: 1, g: 252 / 255, b: 250 / 255).hex, "FFFCFA")
    XCTAssertEqual(RGBA(r: 1.2, g: -0.1, b: 0.5).hex, "FF0080")
    XCTAssertEqual(RGBA(r: 1, g: 0, b: 0, a: 0.5).hex, "80FF0000")
    XCTAssertEqual(RGBA(hex: RGBA(r: 0.2, g: 0.4, b: 0.6, a: 0.25).hex)?.hex, RGBA(r: 0.2, g: 0.4, b: 0.6, a: 0.25).hex)
  }

  // MARK: cache

  func testOperationCacheIsBounded() {
    let cache = ColorOperationCache(limit: 10)
    for i in 0..<25 {
      let c = RGBA(r: Double(i) / 25, g: 0.5, b: 0.5)
      XCTAssertEqual(cache.value(for: c, operation: .highlight(amount: 3, uncapped: false)), c.highlighted(.low))
      XCTAssertLessThanOrEqual(cache.count, 10)
    }
    // Hits return the memoised value.
    let c = RGBA(r: 0.1, g: 0.2, b: 0.3)
    XCTAssertEqual(cache.value(for: c, operation: .withHue(10)), cache.value(for: c, operation: .withHue(10)))
  }
}
