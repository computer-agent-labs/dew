import XCTest
@testable import DewCore

/// The Custom theme's HSLuv rails (`CustomTheme`): whatever the dots, the frame is a light or dark pastel the labels read
/// on, gradients don't go gray, the accent is vivid, and the picker's geometry round-trips.
final class CustomThemeTests: XCTestCase {
  /// Every hue × chroma × intensity a user can reach.
  private var everyTheme: [CustomTheme] {
    var out: [CustomTheme] = []
    for hue in stride(from: 0.0, to: 360, by: 15) {
      for chroma in [0.0, 0.3, 0.7, 1] {
        for intensity in [0.0, 0.5, 1] {
          out.append(CustomTheme(dots: [.init(hue: hue, chroma: chroma)], intensity: intensity))
        }
      }
    }
    return out
  }

  func testTheFrameStaysInMagicsLightAndDarkBands() {
    for theme in everyTheme {
      // Up to the intensity new themes start at: Magic's bands. Past it, the bold end's wider ones.
      let calm = theme.intensity <= CustomTheme.calmIntensity
      let light = theme.frameColor(dark: false).hpluv.lightness
      XCTAssert(((calm ? 85.5 : 79.5)...95.5).contains(light), "light frame L \(light) for \(theme)")
      let darkL = theme.frameColor(dark: true).hsluv.lightness
      XCTAssert((12.5...(calm ? 17.5 : 22.5)).contains(darkL), "dark frame L \(darkL) for \(theme)")
      for dark in [false, true] {
        for sample in CustomTheme(dots: [theme.main, .init(hue: theme.main.hue + 90, chroma: theme.main.chroma)],
                                  intensity: theme.intensity).frameGradient(dark: dark) ?? [] {
          let band = dark ? CustomTheme.darkBand : CustomTheme.lightBand
          XCTAssert((band.lowerBound - 0.5...band.upperBound + 0.5).contains(sample.hsluv.lightness), "\(sample.hex) for \(theme)")
        }
      }
    }
  }

  func testTheBoldEndStartsPastTheCalmIntensityAndOwnsTheWindowMore() {
    XCTAssertEqual(CustomTheme(dots: [.init(hue: 40, chroma: 0.8)], intensity: 0.55).boldness, 0)
    XCTAssertEqual(CustomTheme(dots: [.init(hue: 40, chroma: 0.8)], intensity: 0.2).boldness, 0)
    XCTAssertEqual(CustomTheme(dots: [.init(hue: 40, chroma: 0.8)], intensity: 1).boldness, 1)
    for hue in stride(from: 0.0, to: 360, by: 30) {
      let calm = CustomTheme(dots: [.init(hue: hue, chroma: 0.8)], intensity: 0.55)
      let full = CustomTheme(dots: [.init(hue: hue, chroma: 0.8)], intensity: 1)
      // Light: darker and more of the hue's own color. Dark: lighter.
      XCTAssertLessThan(full.frameColor(dark: false).hsluv.lightness, calm.frameColor(dark: false).hsluv.lightness - 5, "hue \(hue)")
      XCTAssertGreaterThan(full.frameColor(dark: false).hsluv.saturation, calm.frameColor(dark: false).hsluv.saturation + 10, "hue \(hue)")
      XCTAssertGreaterThan(full.frameColor(dark: true).hsluv.lightness, calm.frameColor(dark: true).hsluv.lightness + 5, "hue \(hue)")
    }
    // A gray stays gray and as light as the calm band.
    let gray = CustomTheme(dots: [.init(hue: 40, chroma: 0)], intensity: 1).frameColor(dark: false).hsluv
    XCTAssertLessThan(gray.saturation, 1)
    XCTAssertGreaterThanOrEqual(gray.lightness, 85.5)
  }

  func testLabelsReadOnEveryFrame() {
    for theme in everyTheme {
      for dark in [false, true] {
        let frame = theme.frameColor(dark: dark)
        let primary = LabelInk.primary(dark: dark).composited(over: frame)
        let secondary = LabelInk.secondary(dark: dark).composited(over: frame)
        XCTAssertGreaterThanOrEqual(primary.contrastRatio(with: frame), 7, "primary on \(frame.hex)")
        XCTAssertGreaterThanOrEqual(secondary.contrastRatio(with: frame), 3, "secondary on \(frame.hex)")
      }
    }
  }

  func testGradientsRunRoundTheHueCircleNotThroughGray() {
    // Complementary dots (the worst case for an sRGB blend): every sample keeps the dots' colorfulness.
    let theme = CustomTheme(dots: [.init(hue: 40, chroma: 0.8), .init(hue: 220, chroma: 0.8)], intensity: 0.7)
    let ends = [theme.frameColor(theme.dots[0], dark: false), theme.frameColor(theme.dots[1], dark: false)].map(\.hpluv.pastelSaturation)
    for sample in theme.frameGradient(dark: false) ?? [] {
      XCTAssertGreaterThan(sample.hpluv.pastelSaturation, (ends.min() ?? 0) * 0.9, sample.hex)
    }
    // The short way round: 350 → 20 goes through red (0), not through green.
    let wrap = CustomTheme(dots: [.init(hue: 350, chroma: 1), .init(hue: 20, chroma: 1)])
    let hues = CustomTheme.samples(wrap.dots, count: 7).map(\.hue)
    XCTAssert(hues.allSatisfy { $0 >= 349 || $0 <= 21 }, "\(hues)")
  }

  func testNeonHuesGetADarkerAccentInALightWindow() throws {
    let lime = CustomTheme(dots: [.init(hue: 118, chroma: 0.8)])
    let orange = CustomTheme(dots: [.init(hue: 40, chroma: 0.8)])
    let limeAccent = try XCTUnwrap(lime.accent(dark: false))
    XCTAssertLessThanOrEqual(limeAccent.hsluv.lightness, 54)
    XCTAssertLessThanOrEqual(limeAccent.hsluv.saturation, 90)
    XCTAssertLessThanOrEqual(try XCTUnwrap(CustomTheme(dots: [.init(hue: 320, chroma: 0.8)]).accent(dark: true)).hsluv.saturation, 82.5)
    // Oranges sit lighter (mandarin, not brown); a blue keeps the plain accent lightness.
    XCTAssertEqual(try XCTUnwrap(orange.accent(dark: false)).hsluv.lightness, 66, accuracy: 0.5)
    XCTAssertEqual(try XCTUnwrap(CustomTheme(dots: [.init(hue: 250, chroma: 0.8)]).accent(dark: false)).hsluv.lightness, 62, accuracy: 0.5)
  }

  func testCoolAndNearGrayLightFramesSitLighter() {
    func light(_ hue: Double, _ chroma: Double) -> Double {
      CustomTheme(dots: [.init(hue: hue, chroma: chroma)]).frameColor(dark: false).hpluv.lightness
    }
    func dark(_ hue: Double, _ chroma: Double) -> Double {
      CustomTheme(dots: [.init(hue: hue, chroma: chroma)]).frameColor(dark: true).hsluv.lightness
    }
    let warm = light(25, 0.6)
    XCTAssertEqual(light(245, 0.6) - warm, 3, accuracy: 0.3)   // Sky's blue
    XCTAssertEqual(light(25, 0) - warm, 2.5, accuracy: 0.3)    // a warm gray
    XCTAssertGreaterThan(light(230, 0.15), warm + 3)           // Stone's cool gray: both
    XCTAssertEqual(light(25, 0.35), warm, accuracy: 0.3)       // Clay: neither
    // Dark frames are untouched.
    XCTAssertEqual(dark(245, 0.15), dark(25, 0.6), accuracy: 0.3)
  }

  func testTheAccentIsVividAndAGrayThemeKeepsMandarin() {
    let theme = CustomTheme(dots: [.init(hue: 250, chroma: 0.6)])
    let accent = try! XCTUnwrap(theme.accent(dark: false))
    XCTAssertGreaterThanOrEqual(accent.hsluv.saturation, 78)
    XCTAssert((45...75).contains(accent.hsluv.lightness))
    XCTAssertNil(CustomTheme(dots: [.init(hue: 250, chroma: 0.05)]).accent(dark: false))
  }

  func testDotsAndValuesAreClampedAndSavedThemesToo() throws {
    var theme = CustomTheme(dots: [.init(hue: -30, chroma: 2), .init(hue: 400, chroma: -1), .init(hue: 1, chroma: 1), .init(hue: 2, chroma: 1)],
                            intensity: 3, grain: -1)
    XCTAssertEqual(theme.dots.count, CustomTheme.maxDots)
    XCTAssertEqual(theme.dots[0].hue, 330, accuracy: 0.001)
    XCTAssertEqual(theme.dots[0].chroma, 1)
    XCTAssertEqual(theme.dots[1].hue, 40, accuracy: 0.001)
    XCTAssertEqual(theme.dots[1].chroma, 0)
    XCTAssertEqual(theme.intensity, 1)
    XCTAssertEqual(theme.grain, 0)
    theme.dots = []
    XCTAssertEqual(theme.dots.count, 1, "never without a main dot")

    let decoded = try JSONDecoder().decode(CustomTheme.self, from: Data(#"{"dots":[],"intensity":9,"appearance":"dark"}"#.utf8))
    XCTAssertEqual(decoded.dots.count, 1)
    XCTAssertEqual(decoded.intensity, 1)
    XCTAssertEqual(decoded.appearance, .dark)
    let round = try JSONDecoder().decode(CustomTheme.self, from: Data(CustomTheme.gradientPresets[5].theme.json.utf8))
    XCTAssertEqual(round, CustomTheme.gradientPresets[5].theme)
    XCTAssertEqual(round.json, CustomTheme.gradientPresets[5].theme.json, "stable JSON")
  }

  func testThePickersGeometryRoundTrips() {
    let size = CGSize(width: 272, height: 272)
    for dot in [CustomTheme.Dot(hue: 0, chroma: 1), .init(hue: 123, chroma: 0.4), .init(hue: 300, chroma: 0.9)] {
      let back = CustomTheme.dot(at: CustomTheme.point(of: dot, in: size), in: size)
      XCTAssertEqual(back.hue, dot.hue, accuracy: 0.01)
      XCTAssertEqual(back.chroma, dot.chroma, accuracy: 0.01)
    }
    // Past the circle is full chroma; the center is gray.
    XCTAssertEqual(CustomTheme.dot(at: CGPoint(x: 0, y: 0), in: size).chroma, 1)
    XCTAssertEqual(CustomTheme.dot(at: CGPoint(x: 136, y: 136), in: size).chroma, 0)
  }

  func testANewDotGoesIntoTheWidestGap() {
    XCTAssertEqual(CustomTheme(dots: [.init(hue: 40, chroma: 0.8)]).nextDot().hue, 100, accuracy: 0.01)
    // Dusk (265°, 340°): the widest gap is 340° → 265° round 0°, middle 122.5°.
    let dusk = CustomTheme(dots: [.init(hue: 265, chroma: 0.6), .init(hue: 340, chroma: 0.55)])
    XCTAssertEqual(dusk.nextDot().hue, 122.5, accuracy: 0.01)
  }

  func testEveryPresetIsDistinctAndOnTheRails() {
    let presets = CustomTheme.presetPages.flatMap { $0 }
    XCTAssert(CustomTheme.presetPages.allSatisfy { $0.count <= 7 }, "7 swatches fit the picker's row")
    XCTAssertEqual(CustomTheme.presetPage(for: CustomTheme.quietPresets[1].theme), 2)
    XCTAssertEqual(Set(presets.map(\.name)).count, presets.count)
    XCTAssertEqual(Set(presets.map(\.theme.dots)).count, presets.count)
    XCTAssert(CustomTheme.colorPresets.allSatisfy { !$0.theme.isGradient })
    XCTAssert(CustomTheme.gradientPresets.allSatisfy { $0.theme.isGradient })
    // A swatch's colors go by its own name, whatever their strength; colors mixed by hand by their hues.
    var lilac = CustomTheme.default.taking(CustomTheme.colorPresets[6])
    lilac.intensity = 0.9
    XCTAssertEqual(lilac.colorNames, "Lilac")
    XCTAssertEqual(CustomTheme.default.taking(CustomTheme.gradientPresets[4]).colorNames, "Dusk")
    XCTAssertEqual(CustomTheme(dots: [.init(hue: 200, chroma: 0.6), .init(hue: 330, chroma: 0.5)]).colorNames, "Teal and pink")
  }

  @MainActor
  func testThePaletteTakesTheCustomTheme() {
    let palette = Palette(setting: .custom)
    palette.customTheme = CustomTheme(dots: [.init(hue: 40, chroma: 0.8), .init(hue: 350, chroma: 0.6)], grain: 0.4, appearance: .dark)
    XCTAssertEqual(palette.preferredColorScheme, .dark)
    XCTAssertEqual(palette.frameGradient?.count, 17)
    XCTAssertEqual(palette.frameGrain, 0.2, accuracy: 0.001)
    // A bold theme's glass is a touch more solid: 4 points at full intensity, none at the softest.
    palette.customTheme.intensity = 1
    XCTAssertEqual(palette.frameGlassFillOpacity(dark: true), Palette.glassFillOpacity(dark: true) + 0.04, accuracy: 0.0001)
    XCTAssertEqual(palette.frameGlassFillOpacity(dark: false), Palette.glassFillOpacity(dark: false) + 0.04, accuracy: 0.0001)
    palette.customTheme.intensity = 0
    XCTAssertEqual(palette.frameGlassFillOpacity(dark: true), Palette.glassFillOpacity(dark: true), accuracy: 0.0001)
    palette.customTheme.intensity = 1
    palette.customTheme.dots = [.init(hue: 40, chroma: 0.8)]
    palette.customTheme.appearance = .auto
    XCTAssertNil(palette.frameGradient)
    XCTAssertNil(palette.preferredColorScheme, "auto follows the Mac")
    // Another theme: no gradient, no grain.
    palette.customTheme.grain = 1
    palette.setting = .light
    XCTAssertNil(palette.frameGradient)
    XCTAssertEqual(palette.frameGrain, 0)
    XCTAssertEqual(palette.frameGlassFillOpacity(dark: true), Palette.glassFillOpacity(dark: true))
    // Incognito wins over Custom.
    palette.setting = .custom
    palette.incognito = true
    XCTAssertEqual(palette.preferredColorScheme, .dark)
    XCTAssertEqual(palette.frameGrain, 0)
    XCTAssertEqual(palette.frameGlassFillOpacity(dark: true), InkGlass.glassFillOpacity)
  }

  @MainActor
  func testPreferencesKeepTheCustomTheme() {
    let defaults = UserDefaults(suiteName: TestDefaults.name("custom-theme-"))!
    let preferences = Preferences(defaults: defaults)
    XCTAssertEqual(preferences.customTheme, .default)
    preferences.customTheme = CustomTheme.gradientPresets[2].theme
    XCTAssertEqual(Preferences(defaults: defaults).customTheme, CustomTheme.gradientPresets[2].theme)
  }
}
