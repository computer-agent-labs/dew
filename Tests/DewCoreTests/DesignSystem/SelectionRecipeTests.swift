import AppKit
import XCTest

@testable import DewCore

/// A selected thing's fill (`SelectionRecipe`) keeps its accent's hue whatever the window shows through it, and its words
/// stay readable on it.
final class SelectionRecipeTests: XCTestCase {
  private struct Accent { let name: String; let light: RGBA, dark: RGBA }
  private let accents = [
    Accent(name: "mandarin", light: RGBA(r: 0.969, g: 0.361, b: 0), dark: RGBA(r: 1, g: 0.6, b: 0.341)),
    Accent(name: "fig", light: RGBA(r: 0.612, g: 0.42, b: 1), dark: RGBA(r: 0.718, g: 0.545, b: 1)),
    Accent(name: "green", light: RGBA(r: 0, g: 0.737, b: 0.224), dark: RGBA(r: 0.02, g: 0.827, b: 0.275)),
    Accent(name: "yellow", light: RGBA(r: 0.95, g: 0.8, b: 0.1), dark: RGBA(r: 0.95, g: 0.8, b: 0.1)),
  ]
  /// What the sidebar's glass shows over a blue, a lilac and a neutral part of a desktop picture.
  private let frames = (light: [RGBA(r: 0.843, g: 0.976, b: 0.988), RGBA(r: 0.835, g: 0.835, b: 0.988), RGBA(r: 1, g: 0.988, b: 0.98)],
                        dark: [RGBA(r: 0.102, g: 0.157, b: 0.212), RGBA(r: 0.094, g: 0.102, b: 0.243), RGBA(r: 0.082, g: 0.09, b: 0.118)])

  private func over(_ top: RGBA, _ under: RGBA) -> RGBA {
    RGBA(r: top.r * top.a + under.r * (1 - top.a), g: top.g * top.a + under.g * (1 - top.a), b: top.b * top.a + under.b * (1 - top.a))
  }

  func testASelectedFillKeepsItsAccentsHueAndReadableWordsOnEveryFrame() {
    for accent in accents {
      for dark in [false, true] {
        let source = dark ? accent.dark : accent.light
        let ink = dark ? RGBA(r: 0.906, g: 0.91, b: 0.922) : RGBA(r: 0.157, g: 0.169, b: 0.216)
        for other in [false, true] {
          let fill = SelectionRecipe.fill(source, dark: dark, other: other)
          for frame in dark ? frames.dark : frames.light {
            let shown = over(fill, frame)
            let label = "\(accent.name) \(dark ? "dark" : "light")\(other ? " other" : "")"
            XCTAssertGreaterThanOrEqual(ink.contrastRatio(with: shown), Contrast.text, "\(label): its words")
            guard !other else { continue }
            let turn = abs((shown.oklch.h - source.oklch.h + 540).truncatingRemainder(dividingBy: 360) - 180)
            XCTAssertLessThan(turn, 25, "\(label): its hue, \(shown.oklch.h) for \(source.oklch.h)")
          }
        }
      }
    }
  }

  /// Fig as quiet as the accent is the default desktop picture's lilac: a Side page's fill stays apart from it.
  func testASidePagesFillShowsOnALilacWindow() {
    for dark in [false, true] {
      let fig = dark ? accents[1].dark : accents[1].light, frame = dark ? frames.dark[1] : frames.light[1]
      for other in [false, true] {
        let shown = over(SelectionRecipe.fill(fig, dark: dark, other: other, side: true), frame)
        XCTAssertGreaterThan(shown.oklabDistance(to: frame), 0.03, "\(dark ? "dark" : "light")\(other ? " other" : "")")
      }
    }
  }

  /// A favorite at rest shows on a white window (`ThemeLevels.resting`), where the raised face's white didn't.
  func testGlassAtRestShowsOnAWhiteWindow() {
    let white = RGBA(r: 0.988, g: 0.988, b: 0.988), aqua = NSAppearance(named: .aqua)!
    let resting = over(ThemeLevels.fixed.resting.rgba(for: aqua), white), raised = over(ThemeLevels.fixed.raised.rgba(for: aqua), white)
    XCTAssertGreaterThan(resting.oklabDistance(to: white), 0.02)
    XCTAssertLessThan(raised.oklabDistance(to: white), 0.02)
  }

  /// Light's, a white page's Magic and the palest Personal glass take the desktop's color: a favorite at rest is a step
  /// down in that color, never a gray patch on it.
  func testGlassAtRestKeepsTheWindowsColor() {
    let aqua = NSAppearance(named: .aqua)!
    let cream = RGBA(r: 1, g: 0.945, b: 0.851)
    let sky = CustomTheme(dots: [.init(hue: 240, chroma: 0.6)], intensity: 0.2).frameColor(dark: false)
    for (name, levels) in [("Light", ThemeLevels.fixed), ("Magic on white", ThemeLevels(base: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))),
                           ("a pale Personal", ThemeLevels(base: NSColor(srgbRed: sky.r, green: sky.g, blue: sky.b, alpha: 1)))] {
      for (color, window) in [("cream", cream), ("blue", frames.light[0]), ("lilac", frames.light[1])] {
        let shown = over(levels.resting.rgba(for: aqua), window).oklch, under = window.oklch
        XCTAssertGreaterThan(shown.c, under.c * 0.85, "\(name), \(color): its color")
        let turn = abs((shown.h - under.h + 540).truncatingRemainder(dividingBy: 360) - 180)
        XCTAssertLessThan(turn, 5, "\(name), \(color): its hue")
        XCTAssertLessThan(shown.l, under.l - 0.02, "\(name), \(color): a step down, so it shows")
      }
    }
  }

  /// On a Personal theme's colorful window a favorite at rest is lighter, never a gray or beige patch in it.
  func testGlassAtRestIsLighterThanAPersonalWindow() {
    let aqua = NSAppearance(named: .aqua)!
    for (base, window) in [(NSColor(srgbRed: 0.92, green: 0.87, blue: 0.81, alpha: 1), RGBA(r: 0.827, g: 0.89, b: 0.89)),
                           (NSColor(srgbRed: 0.75, green: 0.93, blue: 0.79, alpha: 1), RGBA(r: 0.753, g: 0.922, b: 0.878))] {
      let shown = over(ThemeLevels(base: base).resting.rgba(for: aqua), window)
      XCTAssertGreaterThan(shown.oklch.l, window.oklch.l + 0.02)
      XCTAssertGreaterThan(shown.g, shown.r, "the window's color still shows")
    }
  }

  /// In dark a favorite at rest is lighter than the window, never a hole in it.
  func testGlassAtRestIsLighterThanADarkWindow() {
    let darkAqua = NSAppearance(named: .darkAqua)!
    for frame in frames.dark {
      XCTAssertGreaterThan(over(ThemeLevels.fixed.resting.rgba(for: darkAqua), frame).oklch.l, frame.oklch.l + 0.02)
    }
  }

  func testAGrayAccentStaysGrayAndThePageInFrontHasMoreColor() {
    let gray = RGBA(r: 0.5, g: 0.5, b: 0.5)
    for dark in [false, true] {
      XCTAssertLessThan(SelectionRecipe.fill(gray, dark: dark, other: false).oklch.c, 0.002)
      let front = SelectionRecipe.fill(accents[0].light, dark: dark, other: false).oklch
      let other = SelectionRecipe.fill(accents[0].light, dark: dark, other: true).oklch
      XCTAssertGreaterThan(front.c, other.c + 0.01)
    }
  }
}
