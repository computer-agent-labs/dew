import AppKit
import XCTest
@testable import DewCore

/// The foundation's levels (design rule C16): one formula, the fixed values it gives on Brand zero, and what it keeps on
/// any theme's background.
@MainActor
final class ColorLevelsTests: XCTestCase {
  /// Light, Dark and System draw the written-out values; the formula on Brand zero gives the same (to the byte, a
  /// half rounded either way aside), so Magic and Personal take the very same steps.
  func testFixedValuesAreTheFormulaOnBrandZero() {
    for (levels, fixed) in [(ColorLevels(base: ColorLevels.lightZero), ColorLevels.fixedLight),
                            (ColorLevels(base: ColorLevels.darkZero), ColorLevels.fixedDark)] {
      for (made, written) in zip(levels.backgrounds + levels.texts, fixed.backgrounds + fixed.texts) {
        assertHex(made, written, tolerance: 1)
      }
    }
    let fixed = ThemeLevels.fixed
    assertHex(fixed.background1.rgba(for: Appearances.light), "FFFCFA", tolerance: 0)
    assertHex(fixed.background2.rgba(for: Appearances.dark), "1C1E27", tolerance: 0)
    assertHex(fixed.textSecondary.rgba(for: Appearances.light), "484C5B", tolerance: 0)
    XCTAssertEqual(ThemeLevels.of(.staticBackground), .fixed, "Brand zero: the fixed levels")
  }

  /// A level keeps the base's hue and never has less of its color: a step from a warm near-white is a warmer, deeper
  /// near-white, not a gray. The formula before laid a cool ink over the base, and its steps from #FFFCFA lost most of
  /// their color (#E3E1E0 at the deepest). The see-through levels over the base are the solid ones.
  func testLevelsKeepTheBaseHueAndNeverTurnGray() {
    for hex in ["FFFCFA", "15171E", "E8F5E9", "FCE4EC", "202536", "B3F0C7", "121216"] {
      let levels = ColorLevels(base: RGBA(hex: hex)!)
      let start = levels.base.oklch
      for (i, level) in levels.backgrounds.enumerated() {
        let tone = level.oklch
        XCTAssertGreaterThanOrEqual(tone.c, start.c - 0.0005, "\(hex) level \(i + 1): no grayer than the base (\(level.hex))")
        if start.c > 0.01 {
          let turn = abs(tone.h - start.h).truncatingRemainder(dividingBy: 360)
          XCTAssertLessThan(min(turn, 360 - turn), 2, "\(hex) level \(i + 1): the base's hue (\(level.hex))")
        }
        XCTAssertEqual(tone.l - start.l, Double(i) * (levels.isLight ? -ColorLevels.lightStep : ColorLevels.darkStep), accuracy: 0.001,
                       "\(hex) level \(i + 1): even steps")
        guard i > 0 else { continue }
        assertHex(levels.glass[i].composited(over: levels.base), level.hex, tolerance: 1)
        XCTAssertLessThan(levels.glass[i].a, 0.5, "\(hex) level \(i + 1): see-through")
      }
    }
  }

  /// Text is an ink with color, not a gray (Dew's navy in light, near white in Dark's hue), the same on every theme.
  func testTextIsAnInkNotAGray() {
    let light = ColorLevels(base: ColorLevels.lightZero), dark = ColorLevels(base: ColorLevels.darkZero)
    let ink = ColorLevels.darkZero.oklch
    for (i, text) in light.texts.prefix(3).enumerated() {
      XCTAssertGreaterThan(text.oklch.c, 0.015, "light text \(i + 1) (\(text.hex)) has color")
      XCTAssertEqual(text.oklch.h, ink.h, accuracy: 6, "light text \(i + 1) (\(text.hex)): the ink's hue")
    }
    XCTAssertGreaterThan(dark.texts[3].oklch.c, dark.texts[0].oklch.c, "dark text takes more of Dark's color as it dims")
    // Magic's and Personal's words are Light's and Dark's (the owner's word, 2026-12-18): not tinted by the theme.
    for hex in ["E8F5E9", "202536", "FCE4EC", "B3F0C7", "3A2440", "121216"] {
      let levels = ColorLevels(base: RGBA(hex: hex)!)
      for (text, fixed) in zip(levels.texts, levels.isLight ? ColorLevels.fixedLight.texts : ColorLevels.fixedDark.texts) {
        assertHex(text, fixed, tolerance: 0)
      }
    }
  }

  /// The emboss's light reads the same on every face: full on a near-white key, less on a colored or dark one, and
  /// always in the theme's hue, near white.
  func testTheRimFollowsTheFace() {
    let light = ColorLevels(base: ColorLevels.lightZero), dark = ColorLevels(base: ColorLevels.darkZero)
    XCTAssertEqual(light.rim.peak, 1, accuracy: 0.001, "a near-white key: full")
    let mandarin = light.rim(on: RGBA(r: 0.969, g: 0.361, b: 0)).peak
    XCTAssertGreaterThan(mandarin, 0.25)
    XCTAssertLessThan(mandarin, 0.6)
    XCTAssertGreaterThan(dark.rim.peak, 0.15)
    XCTAssertLessThan(dark.rim.peak, 0.4)
    for levels in [light, dark, ColorLevels(base: RGBA(hex: "121216")!)] {
      XCTAssertGreaterThan(levels.rim.color.oklch.l, 0.98, "Light, Dark and Incognito: near white")
    }
    // Magic's and Personal's light takes its face's color: lighter than the face, in its hue, with color in it.
    for (base, face) in [("202536", "2E384B"), ("3A2440", "432B4A"), ("B3F0C7", "A7E7BC"), ("E8F5E9", "F75C00")] {
      let levels = ColorLevels(base: RGBA(hex: base)!), faceColor = RGBA(hex: face)!
      let rim = levels.rim(on: faceColor).color.oklch, own = faceColor.oklch
      XCTAssertGreaterThan(rim.l, own.l, "\(base): lighter than its face")
      XCTAssertGreaterThan(rim.c, 0.015, "\(base): tinted, not white")
      XCTAssertLessThan(abs(remainder(rim.h - own.h, 360)), 12, "\(base): in its face's hue")
      // As bright as a white light would be there: the same lift off the face (opacity times distance), until full.
      let tone = levels.base.oklch, lit = levels.rim(on: faceColor)
      let white = levels.isLight ? RGBA(r: 1, g: 1, b: 1)
        : RGBA(oklch: OKLCH(l: ColorLevels.rimLightness, c: min(ColorLevels.rimChromaCap, tone.c * 0.5), h: tone.h))
      let whitePeak = min(1, ((levels.isLight ? ColorLevels.lightRimStep : ColorLevels.darkRimStep) / white.oklabDistance(to: faceColor)).squareRoot())
      if lit.peak < 1, whitePeak < 1 {
        XCTAssertEqual(lit.peak * lit.color.oklabDistance(to: faceColor), whitePeak * white.oklabDistance(to: faceColor),
                       accuracy: 0.01, "\(base): the same lift as a white light")
      }
    }
  }

  /// A raised face with no fill of its own: the recipe's white on Light, Dark and System, exactly; on a colorful base,
  /// as see-through and as light as that white makes it, but keeping the base's color. White 42 % over a light green
  /// frame came out cream (chroma 0.065 to 0.037).
  func testARaisedFaceKeepsTheThemesColor() {
    let recipe = [GlassRecipe.raised, GlassRecipe.raisedHover, GlassRecipe.raisedSelected]
    for (levels, dark) in [(ColorLevels(base: ColorLevels.lightZero), false), (ColorLevels(base: ColorLevels.darkZero), true)] {
      for (face, step) in zip(levels.raised, recipe) {
        XCTAssertEqual(face, RGBA(r: 1, g: 1, b: 1, a: dark ? step.dark : step.light), "Brand zero: the recipe's white")
      }
    }
    for hex in ["C5D3A4", "B3F0C7", "FCE4EC", "202536", "3A2440"] {
      let levels = ColorLevels(base: RGBA(hex: hex)!), base = levels.base.oklch
      for (face, step) in zip(levels.raised, recipe) {
        let opacity = levels.isLight ? step.light : step.dark
        let shown = face.composited(over: levels.base).oklch
        let white = RGBA(r: 1, g: 1, b: 1, a: opacity).composited(over: levels.base).oklch
        XCTAssertEqual(face.a, opacity, "\(hex): as see-through as the recipe's white")
        XCTAssertEqual(shown.l, white.l, accuracy: 0.02, "\(hex): as light as the recipe's white makes it")
        XCTAssertGreaterThanOrEqual(shown.c, white.c - 0.0005, "\(hex): no more drained than under white (\(face.hex))")
        XCTAssertLessThan(abs(remainder(shown.h - base.h, 360)), 6, "\(hex): in the base's hue")
      }
    }
    // The owner's light green frame (Personal) and a mint one, at rest: most of their color kept.
    for hex in ["C5D3A4", "B3F0C7"] {
      let levels = ColorLevels(base: RGBA(hex: hex)!)
      XCTAssertGreaterThan(levels.raised[0].composited(over: levels.base).oklch.c, levels.base.oklch.c * 0.85, hex)
    }
    assertHex(ThemeLevels.fixed.raised.rgba(for: Appearances.light).composited(over: ColorLevels.lightZero),
              RGBA(r: 1, g: 1, b: 1, a: GlassRecipe.raised.light).composited(over: ColorLevels.lightZero).hex, tolerance: 0)
  }

  /// Each step goes the same way, away from the base, and text keeps its floor on Background 4, the
  /// deepest surface words sit on: primary 7:1, secondary 4.5:1, tertiary 3:1. On Light and Dark, the Ink glass, Magic
  /// frames from pages of every lightness and Personal's most colorful light and dark frames.
  func testEveryBaseKeepsTheStepsAndTheTextFloors() {
    var bases = [ColorLevels.lightZero, ColorLevels.darkZero, RGBA(hex: "121216")!]
    for lightness in stride(from: 5.0, through: 95.0, by: 10.0) {
      for saturation in [30.0, 90.0] {
        bases.append(RGBA(hsluv: HSLuvColor(hue: 140, saturation: saturation, lightness: lightness)).roundedToHPLuv())
      }
    }
    for dots in [[CustomTheme.Dot(hue: 150, chroma: 1)], [CustomTheme.Dot(hue: 320, chroma: 1)]] {
      let theme = CustomTheme(dots: dots, intensity: 1)
      bases += [theme.frameColor(dark: false), theme.frameColor(dark: true)]
    }
    for base in bases {
      let levels = ColorLevels(base: base)
      let distances = levels.backgrounds.map { $0.contrastRatio(with: levels.base) }
      XCTAssertEqual(distances, distances.sorted(), "\(base.hex): each level a step further from the base")
      for (text, floor) in zip(levels.texts, ColorLevels.textFloor) {
        guard let floor else { continue }
        XCTAssertGreaterThanOrEqual(text.contrastRatio(with: levels.backgrounds[3]), floor - 0.01, "\(base.hex): \(text.hex)")
      }
    }
  }

  /// The kept formula gives a background's own levels, whichever color object brings it: a light value with another dark
  /// one is another background.
  func testTheKeptFormulaIsTheBackgroundsOwn() {
    let light = RGBA(hex: "E8F5E9")!, dark = RGBA(hex: "202536")!, otherDark = RGBA(hex: "3A2440")!
    for (a, b) in [(NSColor.dynamic(light: light, dark: dark), NSColor.dynamic(light: light, dark: dark)),
                   (NSColor(themeRGBA: light), NSColor(themeRGBA: light))] {
      XCTAssertEqual(ThemeLevels.formula(on: a), ThemeLevels(base: a))
      XCTAssertEqual(ThemeLevels.formula(on: b), ThemeLevels(base: a))
    }
    let other = NSColor.dynamic(light: light, dark: otherDark)
    XCTAssertEqual(ThemeLevels.formula(on: other), ThemeLevels(base: other))
    XCTAssertNotEqual(ThemeLevels.formula(on: other), ThemeLevels.formula(on: NSColor.dynamic(light: light, dark: dark)))
  }

  /// A role's mark and ink read on every background of the theme they're drawn on (design rule C17): a Magic or
  /// Personal base deeper than Light's moves them further than the fixed ones.
  func testRolesReadOnEveryTheme() {
    for hex in ["FFFCFA", "15171E", "E8F5E9", "FFD9C2", "B3F0C7", "202536", "3A2440"] {
      let levels = ThemeLevels(base: NSColor(themeRGBA: RGBA(hex: hex)!))
      for role in Role.allCases {
        for (appearance, backgrounds) in [(Appearances.light, levels.light.backgrounds), (Appearances.dark, levels.dark.backgrounds)] {
          let mark = levels.mark(role).rgba(for: appearance), ink = levels.ink(role).rgba(for: appearance)
          XCTAssertGreaterThanOrEqual(mark.minimumContrast(over: backgrounds), Contrast.icon - 0.01, "\(hex) \(role) mark")
          XCTAssertGreaterThanOrEqual(ink.minimumContrast(over: backgrounds), Contrast.text - 0.01, "\(hex) \(role) ink")
        }
      }
    }
  }

  /// A Magic page's levels are the formula on its frame, in the page's hue; Personal's on its frame; Incognito's on the
  /// ink frame; Light, Dark and System the fixed ones. The quiet key and the title bar read them.
  func testEachThemeTakesItsOwnLevels() {
    let magic = Palette(setting: .magic)
    magic.apply(page: PageColors(themeColor: RGBA(hex: "2E7D32")))
    let frame = magic.background.rgba(for: Appearances.light)
    assertHex(magic.levels.background2.rgba(for: Appearances.light), ColorLevels(base: frame).backgrounds[1].hex, tolerance: 0)
    XCTAssertEqual(magic.levels.background3.rgba(for: Appearances.light).hsluv.hue, frame.hsluv.hue, accuracy: 6,
                   "a Magic level keeps the page's hue")

    let personal = Palette(setting: .custom)
    personal.customTheme = CustomTheme(dots: [.init(hue: 200, chroma: 0.8)])
    let personalFrame = personal.background.rgba(for: Appearances.light)
    assertHex(personal.titleBar.rgba(for: Appearances.light), ColorLevels(base: personalFrame).backgrounds[1].hex, tolerance: 0)

    let incognito = Palette(setting: .light, incognito: true)
    XCTAssertEqual(incognito.levels, InkGlass.levels)
    XCTAssertFalse(InkGlass.levels.light.isLight, "the ink frame is dark in either appearance")

    for setting in [ColorSchemeSetting.light, .dark, .system] {
      XCTAssertEqual(Palette(setting: setting).levels, .fixed, "\(setting)")
    }
  }

  /// Fast helpers (`ColorLevels.background2`, `ColorLevels.rim(base:on:)`, `ThemeLevels.rim(for:dark:on:)`) and
  /// RGBA-keyed `ThemeLevels.of` caching match the full formula on both opaque and dynamic colors.
  func testFastHelpersAndDynamicCacheMatchFullFormula() {
    for hex in ["FFFCFA", "15171E", "E8F5E9", "202536", "B3F0C7", "3A2440"] {
      let base = RGBA(hex: hex)!
      let full = ColorLevels(base: base)
      assertHex(ColorLevels.background2(base: base), full.backgrounds[1].hex, tolerance: 0)
      let face = RGBA(hex: "F75C00")!
      XCTAssertEqual(ColorLevels.rim(base: base, on: face), full.rim(on: face))
      let color = NSColor(themeRGBA: base)
      XCTAssertEqual(ThemeLevels.rim(for: color, dark: !base.prefersLightScheme, on: face),
                     ThemeLevels.of(color).rim(dark: !base.prefersLightScheme, on: face))
    }
    let light = RGBA(hex: "E8F5E9")!, dark = RGBA(hex: "202536")!
    let dyn1 = NSColor.dynamic(light: light, dark: dark)
    let dyn2 = NSColor.dynamic(light: light, dark: dark)
    XCTAssertEqual(ThemeLevels.of(dyn1), ThemeLevels.of(dyn2))
    let brandZeroDyn = NSColor.dynamic(light: ColorLevels.lightZero, dark: ColorLevels.darkZero)
    XCTAssertEqual(ThemeLevels.of(brandZeroDyn), .fixed)
  }
}
