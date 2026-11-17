#if DEW_MAX_GLASS
import AppKit
import XCTest
@testable import DewCore

/// Our glass with Increase Contrast (`MaxGlassRecipe.contrast`, drawn by `MaxGlassModifier`): a denser veil under the
/// fill and a 1 pt edge in a contrasting colour, light and dark; with Reduce Transparency, the flat colour and the edge.
/// Runs with `make test GLASS=own` (or `max`).
@MainActor
final class MaxGlassContrastTests: XCTestCase {
  func testNothingChangesWithoutIncreaseContrast() {
    for dark in [false, true] {
      for reduce in [false, true] {
        XCTAssertNil(MaxGlassRecipe.contrast(increase: false, dark: dark, reduceTransparency: reduce), "dark \(dark) RT \(reduce)")
      }
    }
  }

  func testLightGlassGetsADarkEdgeAndALightVeil() throws {
    let c = try XCTUnwrap(MaxGlassRecipe.contrast(increase: true, dark: false, reduceTransparency: false))
    XCTAssertEqual(c.edgeWhite, 0)
    XCTAssertEqual(c.edgeAlpha, 0.6)
    XCTAssertEqual(c.edgeWidth, 1)
    let veil = try XCTUnwrap(c.veil)
    XCTAssertEqual(veil.alpha, MaxGlassRecipe.contrastVeilAlpha)
    XCTAssertEqual(veil.components?.first ?? -1, 0.93, accuracy: 1e-6)   // Reduce Transparency's light colour
  }

  func testDarkGlassGetsALightEdgeAndADarkVeil() throws {
    let c = try XCTUnwrap(MaxGlassRecipe.contrast(increase: true, dark: true, reduceTransparency: false))
    XCTAssertEqual(c.edgeWhite, 1)
    XCTAssertEqual(c.edgeAlpha, 0.55)
    XCTAssertEqual(c.edgeWidth, 1)
    let veil = try XCTUnwrap(c.veil)
    XCTAssertEqual(veil.alpha, MaxGlassRecipe.contrastVeilAlpha)
    XCTAssertEqual(veil.components?.first ?? -1, 0.17, accuracy: 1e-6)   // Reduce Transparency's dark colour
  }

  /// The edge stands out from the glass it's on: far from the veiled glass's grey, light and dark.
  func testTheEdgeContrastsWithTheGlass() throws {
    for dark in [false, true] {
      let c = try XCTUnwrap(MaxGlassRecipe.contrast(increase: true, dark: dark, reduceTransparency: false))
      let glass = MaxGlassRecipe.reducedFill(dark: dark).components?.first ?? 0.5
      let onGlass = glass * (1 - c.edgeAlpha) + c.edgeWhite * c.edgeAlpha
      XCTAssertGreaterThan(abs(onGlass - glass), 0.4, "dark \(dark): the edge \(onGlass) on glass \(glass)")
    }
  }

  func testWithReduceTransparencyTheFlatColourKeepsTheEdgeAndTakesNoVeil() throws {
    for dark in [false, true] {
      let c = try XCTUnwrap(MaxGlassRecipe.contrast(increase: true, dark: dark, reduceTransparency: true))
      XCTAssertNil(c.veil, "dark \(dark): the glass is the flat colour already")
      XCTAssertEqual(c, MaxGlassRecipe.Contrast(veil: nil, edgeWhite: dark ? 1 : 0, edgeAlpha: dark ? 0.55 : 0.6))
    }
  }

  /// Under Dew's own fill (65 % light, 85 % dark), much less of what's behind shows with the veil.
  func testTheVeilCutsWhatShowsThrough() {
    for (dark, fill) in [(false, 0.65), (true, 0.85)] {
      let before = 1 - fill, after = (1 - fill) * (1 - Double(MaxGlassRecipe.contrastVeilAlpha))
      XCTAssertLessThanOrEqual(after, 0.11, "dark \(dark)")
      XCTAssertLessThan(after, before / 3, "dark \(dark)")
    }
  }

  func testAMaterialsFillGetsDenser() throws {
    let light = CGColor(srgbRed: 0.96, green: 0.96, blue: 0.96, alpha: 0.6)
    let denser = try XCTUnwrap(MaxGlassRecipe.contrastFill(light))
    XCTAssertEqual(denser.alpha, 0.6 + 0.4 * MaxGlassRecipe.contrastVeilAlpha, accuracy: 1e-9)
    XCTAssertEqual(denser.components?.first ?? -1, 0.96, accuracy: 1e-6)   // the same colour
    XCTAssertEqual(MaxGlassRecipe.contrastFill(CGColor(gray: 0.2, alpha: 1))?.alpha, 1)
    XCTAssertNil(MaxGlassRecipe.contrastFill(nil))   // a material with no fill keeps none
    for material in [MaxGlassMaterial.fullScreenUI, .popover, .regular] {
      for dark in [false, true] {
        let fill = try XCTUnwrap(material.recipe(dark: dark).fill)
        XCTAssertGreaterThan(try XCTUnwrap(MaxGlassRecipe.contrastFill(fill)).alpha, fill.alpha, "\(material) dark \(dark)")
      }
    }
  }

  /// The setting flipping while Dew runs reaches the glass: the display-options notification reads it again.
  func testTheSettingIsFollowedLive() {
    let center = NotificationCenter()
    var settings = (increaseContrast: false, reduceTransparency: false)
    let display = MaxGlassDisplay(center: center) { settings }
    XCTAssertFalse(display.increaseContrast)
    XCTAssertFalse(display.reduceTransparency)

    settings.increaseContrast = true
    XCTAssertFalse(display.increaseContrast, "read only on the notification")
    center.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    XCTAssertTrue(display.increaseContrast)

    settings = (true, true)
    center.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    XCTAssertTrue(display.increaseContrast)
    XCTAssertTrue(display.reduceTransparency)

    settings = (false, false)   // and back
    center.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    XCTAssertFalse(display.increaseContrast)
    XCTAssertFalse(display.reduceTransparency)
  }

  func testTheAppsDisplayStartsAtTheSystemsSetting() {
    XCTAssertEqual(MaxGlassDisplay.shared.increaseContrast, NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    XCTAssertEqual(MaxGlassDisplay.shared.reduceTransparency, NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
  }
}
#endif
