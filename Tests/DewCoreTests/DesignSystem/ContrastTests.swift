import SwiftUI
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

  func testAdjustedForContrastKeepsAReadableColourAndMovesAnUnreadableOne() {
    let blue = RGBA(hex: "1877F2")!
    XCTAssertEqual(black.adjustedForContrast(over: [blue], minimum: Contrast.icon), black)
    // An accent of the band's own colour moves until it reads, hue kept.
    let moved = blue.adjustedForContrast(over: [blue], minimum: Contrast.icon)
    XCTAssertNotNil(moved)
    XCTAssertGreaterThanOrEqual(moved!.contrastRatio(with: blue), Contrast.icon)
    XCTAssertEqual(moved!.hsluv.hue, blue.hsluv.hue, accuracy: 1)
  }

  func testReadableInkKeepsThePreferredInkOrFallsBack() {
    let darkFill = RGBA(hex: "15171E")!
    XCTAssertEqual(darkFill.readableInk(preferring: white), white)
    // White on a light blue (#82b6f5, a profile colour) doesn't read: the ink darkens.
    let lightBlue = RGBA(hex: "82B6F5")!
    let ink = lightBlue.readableInk(preferring: white)
    XCTAssertGreaterThanOrEqual(ink.contrastRatio(with: lightBlue), Contrast.text)
  }

  @MainActor
  func testQuietButtonWordsReadOnTheirFillAtRestHoveredAndPressed() {
    // Light and Dark frames, and a mid-tone frame as Magic can make. Today's grey at 70 % came out at 2.4:1 light and
    // 3.5:1 dark on every quiet button (2026-11-29).
    let frames = [RGBA(hex: "FFFCFA")!, RGBA(hex: "15171E")!, RGBA(hex: "7A6E9E")!]
    for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
      let appearance = NSAppearance(named: appearanceName)!
      for frame in frames {
        for role in [ActionButtonStyle.Role.cancelAction, .surpriseDanger] {
          let c = ActionButtonStyle.colors(for: role, background: Color(nsColor: frame.nsColor), accent: .orange)
          let fill = c.background.srgbRGBA(for: appearance).composited(over: frame)
          let ink = c.foreground.srgbRGBA(for: appearance).composited(over: fill)
          XCTAssertGreaterThanOrEqual(ink.contrastRatio(with: fill), Contrast.text, "\(role) at rest on \(frame), \(appearanceName)")
          guard role == .cancelAction else { continue }
          let hovered = c.hoveredBackground.srgbRGBA(for: appearance).composited(over: frame)
          let hoveredInk = c.hoveredForeground.srgbRGBA(for: appearance).composited(over: hovered)
          XCTAssertGreaterThanOrEqual(hoveredInk.contrastRatio(with: hovered), Contrast.text, "hovered on \(frame), \(appearanceName)")
          // Pressed: StandardButtonStyle draws the hovered ink on the hovered fill one step on.
          let pressed = c.hoveredBackground.highlighted(.low).srgbRGBA(for: appearance).composited(over: frame)
          let pressedInk = c.hoveredForeground.srgbRGBA(for: appearance).composited(over: pressed)
          XCTAssertGreaterThanOrEqual(pressedInk.contrastRatio(with: pressed), Contrast.text, "pressed on \(frame), \(appearanceName)")
        }
      }
    }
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

  @MainActor
  func testToolbarInkKeepsTheAccentOrFallsBackToInk() {
    let light = NSAppearance(named: .aqua)!
    // An accent of the band's own colour isn't recoloured: the glyph takes the band's ink.
    let orange = RGBA(hex: "F48024")!
    let onOrange = ToolbarInk(backgrounds: [orange], isDark: false).accent(Color(nsColor: orange.nsColor))
      .srgbRGBA(for: light)
    XCTAssertGreaterThanOrEqual(onOrange.composited(over: orange).contrastRatio(with: orange), Contrast.icon)
    // An accent that reads on the band is left as it is.
    let blue = RGBA(hex: "0A66C2")!
    let kept = ToolbarInk(backgrounds: [white], isDark: false).accent(Color(nsColor: blue.nsColor)).srgbRGBA(for: light)
    XCTAssertEqual(kept.r, blue.r, accuracy: 0.01)
    XCTAssertEqual(kept.b, blue.b, accuracy: 0.01)
  }
}
