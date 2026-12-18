import XCTest
@testable import DewCore

final class ContrastTests: XCTestCase {
  private let white = RGBA(r: 1, g: 1, b: 1)
  private let black = RGBA(r: 0, g: 0, b: 0)

  func testContrastRatioMatchesWCAG() {
    XCTAssertEqual(white.contrastRatio(with: black), 21, accuracy: 0.01)
    XCTAssertEqual(white.contrastRatio(with: white), 1, accuracy: 0.0001)
    // #777777 on white: the usual 4.48:1.
    XCTAssertEqual(RGBA(hex: "777777")!.contrastRatio(with: white), 4.48, accuracy: 0.01)
  }

  func testTranslucentInkIsCompositedOverItsBackground() {
    let halfBlack = RGBA(r: 0, g: 0, b: 0, a: 0.5)
    let mixed = halfBlack.composited(over: white)
    XCTAssertEqual(mixed.r, 0.5, accuracy: 0.0001)
    XCTAssertEqual(mixed.a, 1)
    XCTAssertEqual(halfBlack.composited(over: white, opacity: 0.5).r, 0.75, accuracy: 0.0001)
  }

  func testAdjustedForContrastKeepsAReadableColorAndMovesAnUnreadableOne() {
    let blue = RGBA(hex: "1877F2")!
    XCTAssertEqual(black.adjustedForContrast(over: [blue], minimum: Contrast.icon), black)
    // An accent of the band's own color moves until it reads, hue kept.
    let moved = blue.adjustedForContrast(over: [blue], minimum: Contrast.icon)
    XCTAssertNotNil(moved)
    XCTAssertGreaterThanOrEqual(moved!.contrastRatio(with: blue), Contrast.icon)
    XCTAssertEqual(moved!.hsluv.hue, blue.hsluv.hue, accuracy: 1)
  }

  func testReadableInkKeepsThePreferredInkOrFallsBack() {
    let darkFill = RGBA(hex: "15171E")!
    XCTAssertEqual(darkFill.readableInk(preferring: white), white)
    // White on a light blue (#82b6f5, a profile color) doesn't read: the ink darkens.
    let lightBlue = RGBA(hex: "82B6F5")!
    let ink = lightBlue.readableInk(preferring: white)
    XCTAssertGreaterThanOrEqual(ink.contrastRatio(with: lightBlue), Contrast.text)
  }

  func testToolbarInkStrengthensOnMidToneBands() {
    // Near-white and near-black bands keep the secondary ink.
    XCTAssertFalse(ToolbarInk(backgrounds: [white], isDark: false).strong)
    XCTAssertFalse(ToolbarInk(backgrounds: [RGBA(hex: "0D1117")!], isDark: true).strong)
    // A mid-tone blue header (light controls on it): secondary falls under 3:1, so primary.
    XCTAssertTrue(ToolbarInk(backgrounds: [RGBA(hex: "1877F2")!], isDark: false).strong)
    // Any point of a gradient counts.
    XCTAssertTrue(ToolbarInk(backgrounds: [white, RGBA(hex: "808080")!], isDark: false).strong)
  }

  /// The band's accent choice (the AppKit app's `Ink.accent`): the accent stays where it reaches 3:1 over every
  /// point of the band, else the glyph takes the band's ink.
  func testToolbarInkKeepsTheAccentOrFallsBackToInk() {
    // An accent of the band's own color doesn't read on it: the band's ink instead.
    let orange = RGBA(hex: "F48024")!
    XCTAssertLessThan(orange.minimumContrast(over: ToolbarInk(backgrounds: [orange], isDark: false).backgrounds), Contrast.icon)
    // An accent that reads on the band is left as it is.
    let blue = RGBA(hex: "0A66C2")!
    XCTAssertGreaterThanOrEqual(blue.minimumContrast(over: ToolbarInk(backgrounds: [white], isDark: false).backgrounds), Contrast.icon)
  }

  /// Disabled navigation glyphs stay visibly dimmed yet pass 3:1 contrast across light, dark, Magic solid,
  /// Magic multi-stop gradient, and Incognito bands, and hover/press plates step up on strong bands.
  func testToolbarInkDisabledIconAndPlateOpacitiesAcrossBands() {
    let cases: [(name: String, backgrounds: [RGBA], isDark: Bool, expectStrong: Bool)] = [
      ("light", [white], false, false),
      ("dark", [RGBA(hex: "1E1E22")!], true, false),
      ("incognito", [RGBA(hex: "18181C")!], true, false),
      ("magic-red", [RGBA(hex: "FF0000")!], false, true),
      ("magic-gradient", [RGBA(hex: "FF0000")!, RGBA(hex: "C026D3")!, RGBA(hex: "1D4ED8")!], true, true),
    ]
    for c in cases {
      let ink = ToolbarInk(backgrounds: c.backgrounds, isDark: c.isDark)
      XCTAssertEqual(ink.strong, c.expectStrong, c.name)
      let opacity = ink.disabledIconOpacity()
      let base = LabelInk.primary(dark: c.isDark)
      if !c.expectStrong {
        // From 0.50, a step at a time until Dew's primary words reach 3:1 (navy, a touch lighter than macOS's label).
        XCTAssertGreaterThanOrEqual(opacity, 0.50, c.name)
        XCTAssertLessThanOrEqual(opacity, 0.62, c.name)
        XCTAssertGreaterThanOrEqual(base.minimumContrast(over: c.backgrounds, opacity: opacity), Contrast.icon, c.name)
        XCTAssertEqual(ink.hoverPlateOpacity, 0.08, accuracy: 0.001, c.name)
        XCTAssertEqual(ink.pressPlateOpacity, 0.14, accuracy: 0.001, c.name)
      } else {
        XCTAssertGreaterThanOrEqual(opacity, 0.68, c.name)
        XCTAssertLessThan(opacity, 0.85, "\(c.name): stays dimmer than enabled ink")
        XCTAssertGreaterThan(ink.hoverPlateOpacity, 0.08, c.name)
        XCTAssertGreaterThan(ink.pressPlateOpacity, 0.14, c.name)
      }
    }
  }
}
