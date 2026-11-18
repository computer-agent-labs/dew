import AppKit
import SwiftUI
import XCTest
@testable import DewCore

final class TokensTests: XCTestCase {
  func testBrandFontRegistersFromFrameworkBundle() {
    XCTAssertTrue(DewFont.registerBundledFonts())
    XCTAssertTrue(DewFont.registerBundledFonts(), "idempotent")
    for weight in [Font.Weight.light, .regular, .medium, .semibold, .bold, .heavy] {
      let name = DewFont.brandPostScriptName(for: weight)
      XCTAssertEqual(NSFont(name: name, size: 12)?.fontName, name)
    }
  }

  /// Found (ed3d5bd9e): the applet tiles, the page favicons and the footer's workspace title share one
  /// left edge, 10 pt in from the tab column's edge, where a row's favicon starts.
  func testTabContentInsetIsTheFaviconsEdge() {
    XCTAssertEqual(Metrics.tabContentInset, 10)
  }

  func testAnimationPolicyHonoursPreference() {
    XCTAssertNotNil(AnimationPolicy.enabled(.fastSnap))
    XCTAssertNil(AnimationPolicy.disabled(.slowSmooth))
    XCTAssertNil(AnimationPolicy.enabled(.instant))
    XCTAssertEqual(EnvironmentValues().animationPolicy, .enabled)
  }
}
